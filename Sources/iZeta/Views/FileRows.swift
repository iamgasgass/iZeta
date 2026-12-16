import SwiftUI
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Miniatura del file (Quick Look) con l'icona del tipo come segnaposto.
struct FileThumbnail: View {
    let url: URL
    let kind: FileKind
    var size: CGFloat = 44
    @State private var image: UIImage?
    @State private var isThumbnail = false
    @State private var resolved = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .overlay {
                        if isThumbnail {
                            Rectangle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                        }
                    }
            } else if resolved {
                KindIcon(url: url, kind: kind, size: size)
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            image = nil
            isThumbnail = false
            resolved = false
            if let (img, thumb) = await SystemFileIcon.systemIcon(for: url, isFolder: kind == .folder, size: size) {
                image = img
                isThumbnail = thumb
            }
            resolved = true
        }
    }
}

struct FileRow: View {
    let item: FileItem
    var selected: Bool? = nil
    var favorite = false

    var body: some View {
        HStack(spacing: 13) {
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.izetaAccent : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            FileThumbnail(url: item.url, kind: item.kind)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(item.name)
                        .font(.system(.body, design: .rounded, weight: .semibold))
                        .lineLimit(2)
                        .truncationMode(.middle)
                    if favorite {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if selected == nil { GlassChevron() }
        }
        .glassRow()
    }

    private var subtitle: String {
        let date = item.modified.formatted(date: .abbreviated, time: .shortened)
        if item.isDirectory {
            let n = item.childCount ?? 0
            return "\(n) \(n == 1 ? "elemento" : "elementi") · \(date)"
        }
        return "\(item.size.byteString) · \(date)"
    }
}

/// Icona del file. Ordine di preferenza:
/// 1. anteprima reale del contenuto (immagini, PDF, video…) fornita da iOS;
/// 2. icona di sistema del tipo di file, se iOS ne fornisce una vera (non il segnaposto generico);
/// 3. icona disegnata da iZeta (`KindIcon`): sempre per le cartelle, e per i tipi che iOS non conosce.
struct SystemFileIcon: View {
    let url: URL
    let kind: FileKind
    var size: CGFloat = 96
    @State private var image: UIImage?
    @State private var isThumbnail = false
    @State private var resolved = false

    var body: some View {
        ZStack(alignment: .bottom) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .overlay {
                        if isThumbnail {
                            Rectangle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                        }
                    }
                    .shadow(color: .black.opacity(isThumbnail ? 0.18 : 0), radius: 2, x: 0, y: 1)
            } else if resolved {
                KindIcon(url: url, kind: kind, size: size)
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size, alignment: .bottom)
        .task(id: url) {
            image = nil
            isThumbnail = false
            resolved = false
            if let (img, thumb) = await Self.systemIcon(for: url, isFolder: kind == .folder, size: size) {
                image = img
                isThumbnail = thumb
            }
            resolved = true
        }
    }

    private static let cache = NSCache<NSString, UIImage>()

    /// Immagine bitmap di un'icona che non ne ha una (es. icone vettoriali di sistema).
    fileprivate static func rendered(_ image: UIImage) -> CGImage? {
        UIGraphicsImageRenderer(size: image.size).image { _ in image.draw(at: .zero) }.cgImage
    }
    private static let thumbFlag = NSCache<NSString, NSNumber>()

    /// Icona o anteprima fornita da iOS; nil se iOS ha solo il segnaposto generico.
    @MainActor
    static func systemIcon(for url: URL, isFolder: Bool, size: CGFloat) async -> (UIImage, Bool)? {
        // Cartelle: sui dispositivi reali iOS restituisce risultati incoerenti (segnaposto grigio se
        // vuota, icona da documento se contiene sottocartelle). Si usa sempre l'icona di iZeta.
        if isFolder { return nil }
        // Tipi per cui iOS ha solo il segnaposto grigio (.ipa, .conf, sconosciuti): nessuna richiesta
        // a iOS, si mostra la pagina bianca del documento generico (KindIcon).
        if IconPolicy.usesGenericDocument(url) { return nil }
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?
            .timeIntervalSinceReferenceDate ?? 0
        let key = "\(url.path)|\(Int(size))|\(mtime)" as NSString
        if let img = cache.object(forKey: key) { return (img, thumbFlag.object(forKey: key)?.boolValue ?? false) }
        #if DEBUG
        // controllo visivo delle icone di riserva (workflow UI Check)
        let forceKindIcons = ProcessInfo.processInfo.arguments.contains("-ForceKindIcons")
        // simula il dispositivo che restituisce il segnaposto per l'icona propria del file
        let forceInherited = ProcessInfo.processInfo.arguments.contains("-ForceInheritedIcons")
        #else
        let forceKindIcons = false
        let forceInherited = false
        #endif

        let scale = UIScreen.main.scale
        let box = CGSize(width: size, height: size)
        var result: (UIImage, Bool)?
        // Anteprima del contenuto. Anche qui iOS può restituire il segnaposto grigio (per esempio
        // l'icona generica delle app per gli .ipa): va scartato, e si passa all'icona del tipo.
        if !forceInherited, IconPolicy.allowsThumbnail(url) {
            let req = QLThumbnailGenerator.Request(fileAt: url, size: box, scale: scale, representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req),
               rep.type == .thumbnail, !IconAnalysis.isGenericPlaceholder(rep.cgImage) {
                result = (rep.uiImage, true)
            }
        }
        if result == nil, !forceKindIcons, !forceInherited {
            let req = QLThumbnailGenerator.Request(fileAt: url, size: box, scale: scale, representationTypes: .icon)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req),
               !IconAnalysis.isGenericPlaceholder(rep.cgImage) {
                result = (rep.uiImage, false)
            }
        }
        if result == nil, !forceKindIcons, !forceInherited {
            let icons = UIDocumentInteractionController(url: url).icons
            if let best = icons.max(by: { $0.size.width < $1.size.width }), best.size.width >= 32,
               !IconAnalysis.isGenericPlaceholder(best.cgImage ?? Self.rendered(best)) {
                result = (best, false)
            }
        }
        // iOS non ha un'icona propria per questo tipo (o restituisce il segnaposto): si usa l'icona di
        // sistema del tipo più vicino a cui è conforme, come fa iOS per i tipi senza icona, e alla fine
        // l'icona di documento generico di iOS.
        if result == nil, !forceKindIcons, let img = await inheritedStockIcon(for: url, size: size) {
            result = (img, false)
        }
        if let result {
            cache.setObject(result.0, forKey: key)
            thumbFlag.setObject(NSNumber(value: result.1), forKey: key)
        }
        return result
    }
}

extension SystemFileIcon {
    private static let probeCache = NSCache<NSString, UIImage>()

    /// Tipi generali in ordine dal più specifico: se un file è conforme a uno di questi, iOS ne
    /// eredita l'icona. I tipi d'app e i pacchetti sono esclusi (la loro icona è il segnaposto grigio).
    private static let parents: [UTType] = [
        .zip, .gzip, .bz2, .archive, .json, .xml, .yaml, .html, .sourceCode, .script,
        .commaSeparatedText, .plainText, .text, .pdf, .image, .audio, .movie, .font,
    ]

    /// Icona di sistema ereditata da un tipo più generale, o quella di documento generico.
    @MainActor
    static func inheritedStockIcon(for url: URL, size: CGFloat) async -> UIImage? {
        var candidates: [(String, String)] = []   // (identificatore, estensione di prova)
        if let own = UTType(filenameExtension: url.pathExtension.lowercased()) {
            for t in parents where own != t && own.conforms(to: t) {
                if let ext = t.preferredFilenameExtension { candidates.append((t.identifier, ext)) }
            }
        }
        // documento generico: un'estensione che nessuna app dichiara
        candidates.append(("generic", "izetadocument"))
        for (id, ext) in candidates {
            let key = "\(id)|\(Int(size))" as NSString
            if let img = probeCache.object(forKey: key) { return img }
            guard let probe = probeFile(ext) else { continue }
            if let img = await stockIcon(for: probe, size: size) {
                probeCache.setObject(img, forKey: key)
                return img
            }
        }
        return nil
    }

    /// File vuoto di prova con l'estensione data, nella cache dell'app.
    private static func probeFile(_ ext: String) -> URL? {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("IconProbes", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("documento.\(ext)")
        if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: Data()) }
        return file
    }

    /// Icona del tipo (mai l'anteprima del contenuto) data da iOS, scartando il segnaposto.
    @MainActor
    private static func stockIcon(for url: URL, size: CGFloat) async -> UIImage? {
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size),
                                               scale: UIScreen.main.scale, representationTypes: .icon)
        if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req),
           !IconAnalysis.isGenericPlaceholder(rep.cgImage) {
            return rep.uiImage
        }
        let icons = UIDocumentInteractionController(url: url).icons
        if let best = icons.max(by: { $0.size.width < $1.size.width }), best.size.width >= 32,
           !IconAnalysis.isGenericPlaceholder(best.cgImage ?? rendered(best)) {
            return best
        }
        return nil
    }
}

/// Icona di iZeta per il tipo: la cartella dell'icona dell'app in azzurro, oppure una pagina con il
/// simbolo del tipo e l'estensione quando iOS non fornisce un'icona propria.
struct KindIcon: View {
    let url: URL
    let kind: FileKind
    var size: CGFloat

    var body: some View {
        if kind == .folder {
            // la cartella dell'icona di iZeta, nei colori delle cartelle di iOS
            Image("FolderIcon")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
        } else if kind == .other || IconPolicy.usesGenericDocument(url) {
            // come l'app File per i tipi senza icona propria (.ipa, .conf, sconosciuti)
            GenericDocumentIcon(size: size)
        } else {
            page
        }
    }

    private var label: String {
        let ext = url.pathExtension.uppercased()
        return ext.count <= 5 ? ext : String(ext.prefix(4))
    }

    private var page: some View {
        let w = size * 0.70, h = size * 0.90, fold = size * 0.18
        return ZStack {
            PageShape(fold: fold)
                .fill(Color(white: 0.98))
                .overlay(PageShape(fold: fold).stroke(Color.black.opacity(0.14), lineWidth: 0.6))
                .shadow(color: .black.opacity(0.16), radius: size * 0.012, y: size * 0.008)
            FoldShape(fold: fold)
                .fill(Color(white: 0.86))
                .frame(width: w, height: h, alignment: .topTrailing)
            VStack(spacing: size * 0.05) {
                Image(systemName: kind.symbol)
                    .font(.system(size: size * 0.26, weight: .medium))
                    .foregroundStyle(kind.tint)
                if !label.isEmpty {
                    Text(label)
                        .font(.system(size: max(7, size * 0.10), weight: .semibold, design: .rounded))
                        .foregroundStyle(Color(white: 0.45))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .padding(.top, fold * 0.6)
        }
        .frame(width: w, height: h)
        .padding(.bottom, size * 0.02)
    }
}

/// Icona di documento generico nello stile di iOS: pagina bianca, angoli arrotondati e angolo in
/// alto a destra piegato verso l'interno. Uguale nel tema chiaro e scuro, come nell'app File.
struct GenericDocumentIcon: View {
    var size: CGFloat

    var body: some View {
        let h = size * 0.86, w = h * 0.735, f = w * 0.32
        return ZStack(alignment: .topLeading) {
            GenericPageShape(fold: f, radius: w * 0.05)
                .fill(LinearGradient(colors: [Color(white: 1.0), Color(white: 0.965)], startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.13), radius: size * 0.012, y: size * 0.006)
                .overlay(GenericPageShape(fold: f, radius: w * 0.05).stroke(Color.black.opacity(0.09), lineWidth: 0.5))
            GenericFlapShape(radius: f * 0.16)
                .fill(LinearGradient(colors: [Color(white: 0.84), Color(white: 0.95), Color.white],
                                     startPoint: .topTrailing, endPoint: .bottomLeading))
                .shadow(color: .black.opacity(0.16), radius: size * 0.01, x: -size * 0.004, y: size * 0.006)
                .frame(width: f, height: f)
                .offset(x: w - f)
        }
        .frame(width: w, height: h)
        .frame(width: size, height: size)
    }
}

/// Contorno della pagina: angolo in alto a destra tagliato in diagonale.
private struct GenericPageShape: Shape {
    let fold: CGFloat
    let radius: CGFloat
    func path(in r: CGRect) -> Path {
        let c = radius
        var p = Path()
        p.move(to: CGPoint(x: r.minX + c, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - fold, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + fold))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
        p.addQuadCurve(to: CGPoint(x: r.maxX - c, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - c), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
        p.addQuadCurve(to: CGPoint(x: r.minX + c, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Lembo piegato: triangolo con l'angolo retto in basso a sinistra, arrotondato.
private struct GenericFlapShape: Shape {
    let radius: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - radius))
        p.addQuadCurve(to: CGPoint(x: r.minX + radius, y: r.maxY), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// Pagina con l'angolo in alto a destra piegato.
private struct PageShape: Shape {
    let fold: CGFloat
    func path(in r: CGRect) -> Path {
        let c = min(fold * 0.25, 4)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + c, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - fold, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + fold))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
        p.addQuadCurve(to: CGPoint(x: r.maxX - c, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - c), control: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
        p.addQuadCurve(to: CGPoint(x: r.minX + c, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Triangolo dell'angolo piegato.
private struct FoldShape: Shape {
    let fold: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.maxX - fold, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - fold, y: r.minY + fold))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + fold))
        p.closeSubpath()
        return p
    }
}

/// Cella della griglia nello stile dell'app File: icona grande, nome, data e dimensione.
struct FileGridCell: View {
    let item: FileItem
    var selected: Bool? = nil

    var body: some View {
        VStack(spacing: 6) {
            SystemFileIcon(url: item.url, kind: item.kind, size: 96)
                .overlay(alignment: .bottomTrailing) {
                    if let selected {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(selected ? Color.white : Color.secondary, selected ? Color.izetaAccent : Color.clear)
                            .background(Circle().fill(selected ? Color.clear : Color(.systemBackground).opacity(0.7)))
                            .offset(x: 6, y: 6)
                    }
                }
                .padding(.bottom, 4)
            Text(item.name)
                .font(.system(size: 15))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
            VStack(spacing: 1) {
                if !item.isDirectory {
                    Text(Self.dateLabel(item.modified))
                }
                Text(item.isDirectory ? Self.countLabel(item.childCount ?? 0) : item.size.byteString)
            }
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .contentShape(Rectangle())
    }

    static func countLabel(_ n: Int) -> String { n == 1 ? "1 elemento" : "\(n) elementi" }

    /// "00:13" oggi, "ieri", "l'altro ieri", altrimenti "12/10/26".
    static func dateLabel(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDateInYesterday(d) { return "ieri" }
        if let two = cal.date(byAdding: .day, value: -2, to: Date()), cal.isDate(d, inSameDayAs: two) { return "l'altro ieri" }
        return d.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year(.twoDigits))
    }
}
