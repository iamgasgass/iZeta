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
                    if item.linkTarget != nil {
                        Image(systemName: "arrow.turn.up.right").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                            .accessibilityLabel("Collegamento")
                    }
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
        let ext = url.pathExtension.lowercased()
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
        // .ipa: iOS dà all'app solo il segnaposto grigio delle app. L'app File mostra l'icona ZIP con
        // scritto "IPA": si compone direttamente, senza chiedere altro a iOS.
        // Tipi generici (.apk, .deb, .conf, tipi non dichiarati…): l'app File mostra la pagina con il
        // punto interrogativo e l'estensione. iOS alle altre app dà la pagina bianca vuota o il quadrato
        // grigio, quindi non si chiede nulla e si compone direttamente l'icona.
        let skipOwn = forceInherited || ext == "ipa" || Self.isGenericType(url)
        // Anteprima del contenuto. Anche qui iOS può restituire il segnaposto grigio (per esempio
        // l'icona generica delle app per gli .ipa): va scartato, e si passa all'icona del tipo.
        if !skipOwn {
            let req = QLThumbnailGenerator.Request(fileAt: url, size: box, scale: scale, representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req),
               rep.type == .thumbnail, !IconAnalysis.isGenericPlaceholder(rep.cgImage) {
                result = (rep.uiImage, true)
            }
        }
        if result == nil, !forceKindIcons, !skipOwn {
            let req = QLThumbnailGenerator.Request(fileAt: url, size: box, scale: scale, representationTypes: .icon)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req),
               !IconAnalysis.isGenericPlaceholder(rep.cgImage), !IconAnalysis.isBlankDocument(rep.cgImage) {
                result = (rep.uiImage, false)
            }
        }
        if result == nil, !forceKindIcons, !skipOwn {
            let icons = UIDocumentInteractionController(url: url).icons
            if let best = icons.max(by: { $0.size.width < $1.size.width }), best.size.width >= 32,
               !IconAnalysis.isGenericPlaceholder(best.cgImage ?? Self.rendered(best)),
               !IconAnalysis.isBlankDocument(best.cgImage ?? Self.rendered(best)) {
                result = (best, false)
            }
        }
        // iOS non ha un'icona per questo tipo (o dà il segnaposto): come l'app File, l'icona ZIP di iOS
        // con l'estensione del file, e per i tipi sconosciuti il punto interrogativo al posto della cerniera.
        if result == nil, !forceKindIcons, let img = await filesStyleIcon(for: url, size: size) {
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
    private static let composedCache = NSCache<NSString, UIImage>()

    /// Estensioni che l'app File mostra sempre con il punto interrogativo.
    static let genericExtensions: Set<String> = ["apk", "xapk", "apks", "aab", "deb", "udeb", "conf"]

    /// Tipi con contenuto per cui iOS ha un'icona propria (immagini, audio/video, testo, PDF, archivi,
    /// documenti Office/iWork, font, 3D…).
    private static let knownContent: [UTType] = [
        .image, .audiovisualContent, .pdf, .text, .archive, .presentation, .spreadsheet, .rtf, .rtfd,
        .flatRTFD, .font, .threeDContent, .usdz, .epub, .compositeContent, .webArchive, .vCard,
    ]

    /// true: tipo generico, senza icona propria in iOS (l'app File lo mostra con il "?").
    static func isGenericType(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext.isEmpty || genericExtensions.contains(ext) { return true }
        if ext == "ipa" { return false }
        guard let type = UTType(filenameExtension: ext), !type.isDynamic else { return true }
        return !knownContent.contains { type.conforms(to: $0) }
    }

    /// Icona nello stile dell'app File per i tipi senza icona propria (vedi DocumentIconComposer).
    @MainActor
    static func filesStyleIcon(for url: URL, size: CGFloat) async -> UIImage? {
        let ext = url.pathExtension
        let label = ext.isEmpty ? "" : ext.uppercased()
        let type = ext.isEmpty ? nil : UTType(filenameExtension: ext.lowercased())
        let zipper = ext.lowercased() == "ipa"
            || (!isGenericType(url) && (type.map { !$0.isDynamic && $0.conforms(to: .archive) } ?? false))
        let key = "\(label)|\(zipper)|\(Int(size))" as NSString
        if let img = composedCache.object(forKey: key) { return img }
        guard let probe = probeFile("zip"), let base = await stockIcon(for: probe, size: size),
              let cg = base.cgImage ?? rendered(base),
              let out = DocumentIconComposer.compose(base: cg, label: label, style: zipper ? .zipper : .unknown)
        else { return nil }
        let img = UIImage(cgImage: out, scale: base.scale, orientation: .up)
        composedCache.setObject(img, forKey: key)
        return img
    }

    /// File vuoto di prova con l'estensione data, nella cache dell'app.
    private static func probeFile(_ ext: String) -> URL? {
        let fm = FileManager.default
        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("IconProbes", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("documento.\(ext)")
        if !fm.fileExists(atPath: file.path) {
            // per lo ZIP un archivio vuoto valido (solo il record di fine archivio)
            let eocd = Data([0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18))
            fm.createFile(atPath: file.path, contents: ext == "zip" ? eocd : Data())
        }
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
            // la cartella dell'icona di iZeta nel colore scelto (predefinito o della cartella), con un
            // foglio bianco che sporge quando contiene qualcosa, come nell'app File
            Image(FolderColors.shared.color(for: url).assetName(filled: Self.hasContents(url)))
                .resizable()
                .interpolation(.high)
                .scaledToFit()
        } else {
            page
        }
    }

    /// true se la cartella contiene almeno un elemento visibile.
    static func hasContents(_ url: URL) -> Bool {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                                                     options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants,
                                                               .skipsPackageDescendants]) else { return false }
        return e.nextObject() != nil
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
            Text(item.linkTarget == nil ? item.name : "↪︎ " + item.name)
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
