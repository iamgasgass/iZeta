import SwiftUI
import QuickLookThumbnailing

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
/// 2. icona di sistema del tipo di file o della cartella, se iOS ne fornisce una vera;
/// 3. icona disegnata da iZeta (`KindIcon`) quando iOS restituisce solo il segnaposto generico
///    (succede sui dispositivi reali per cartelle e tipi che il sistema non conosce).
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
    private static let thumbFlag = NSCache<NSString, NSNumber>()

    /// Icona o anteprima fornita da iOS; nil se iOS ha solo il segnaposto generico.
    @MainActor
    static func systemIcon(for url: URL, isFolder: Bool, size: CGFloat) async -> (UIImage, Bool)? {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?
            .timeIntervalSinceReferenceDate ?? 0
        let key = "\(url.path)|\(Int(size))|\(mtime)" as NSString
        if let img = cache.object(forKey: key) { return (img, thumbFlag.object(forKey: key)?.boolValue ?? false) }
        #if DEBUG
        // controllo visivo delle icone di riserva (workflow UI Check)
        let forceKindIcons = ProcessInfo.processInfo.arguments.contains("-ForceKindIcons")
        #else
        let forceKindIcons = false
        #endif

        let scale = UIScreen.main.scale
        let box = CGSize(width: size, height: size)
        var result: (UIImage, Bool)?
        if !isFolder {
            let req = QLThumbnailGenerator.Request(fileAt: url, size: box, scale: scale, representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req),
               rep.type == .thumbnail {
                result = (rep.uiImage, true)
            }
        }
        if result == nil, !forceKindIcons {
            let req = QLThumbnailGenerator.Request(fileAt: url, size: box, scale: scale, representationTypes: .icon)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req),
               !IconAnalysis.isGenericPlaceholder(rep.uiImage) {
                result = (rep.uiImage, false)
            }
        }
        if result == nil, !isFolder, !forceKindIcons {
            let icons = UIDocumentInteractionController(url: url).icons
            if let best = icons.max(by: { $0.size.width < $1.size.width }), best.size.width >= 32,
               !IconAnalysis.isGenericPlaceholder(best) {
                result = (best, false)
            }
        }
        if let result {
            cache.setObject(result.0, forKey: key)
            thumbFlag.setObject(NSNumber(value: result.1), forKey: key)
        }
        return result
    }
}

/// Riconosce il segnaposto che iOS restituisce quando non ha un'icona per il tipo: un quadrato
/// arrotondato pieno e privo di colore. Le icone vere dei documenti hanno la forma di una pagina
/// (bordi trasparenti ai lati); quella delle cartelle è colorata.
enum IconAnalysis {
    static func isGenericPlaceholder(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        let n = 24
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var opaque = 0
        var saturation = 0.0
        var lumas: [Double] = []
        for i in stride(from: 0, to: px.count, by: 4) {
            let a = Double(px[i + 3]) / 255
            guard a > 0.5 else { continue }
            opaque += 1
            let r = Double(px[i]) / 255 / a, g = Double(px[i + 1]) / 255 / a, b = Double(px[i + 2]) / 255 / a
            let mx = max(r, g, b), mn = min(r, g, b)
            saturation += mx > 0 ? (mx - mn) / mx : 0
            lumas.append(0.299 * r + 0.587 * g + 0.114 * b)
        }
        guard opaque > 0 else { return true }
        let coverage = Double(opaque) / Double(n * n)
        let meanSat = saturation / Double(opaque)
        let meanL = lumas.reduce(0, +) / Double(lumas.count)
        let spread = sqrt(lumas.reduce(0) { $0 + ($1 - meanL) * ($1 - meanL) } / Double(lumas.count))
        // pieno (non a forma di pagina), senza colore e senza disegni interni (solo un gradiente)
        return coverage > 0.78 && meanSat < 0.10 && spread < 0.16
    }
}

/// Icona disegnata da iZeta per il tipo di file: cartella blu oppure pagina con il simbolo del tipo
/// e l'estensione. Usata quando iOS non fornisce un'icona propria.
struct KindIcon: View {
    let url: URL
    let kind: FileKind
    var size: CGFloat

    var body: some View {
        if kind == .folder {
            Image(systemName: "folder.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(LinearGradient(colors: [Color(red: 0.47, green: 0.78, blue: 0.98),
                                                         Color(red: 0.25, green: 0.62, blue: 0.93)],
                                                startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.12), radius: size * 0.015, y: size * 0.01)
                .padding(.horizontal, size * 0.04)
                .padding(.bottom, size * 0.08)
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
