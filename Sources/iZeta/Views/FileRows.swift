import SwiftUI
import QuickLookThumbnailing

/// Miniatura del file (Quick Look) con l'icona del tipo come segnaposto.
struct FileThumbnail: View {
    let url: URL
    let kind: FileKind
    var size: CGFloat = 44
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            } else {
                Image(systemName: kind.symbol)
                    .font(.system(size: size * 0.40, weight: .semibold))
                    .foregroundStyle(kind.tint)
                    .frame(width: size, height: size)
                    .background {
                        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                            .fill(kind.tint.opacity(0.14))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                            .strokeBorder(kind.tint.opacity(0.25), lineWidth: 0.8)
                    }
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            guard [.image, .video, .pdf, .document, .presentation, .spreadsheet, .model3D, .font, .ebook].contains(kind) else { return }
            let scale = UIScreen.main.scale
            let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: scale,
                                                   representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) {
                image = rep.uiImage
            }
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
                    .foregroundStyle(selected ? Color.glassInk : Color.secondary)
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

/// Icona o miniatura di sistema (come nell'app File): icone dei documenti e delle cartelle di iOS,
/// anteprime reali per immagini, video e PDF con le proporzioni originali.
struct SystemFileIcon: View {
    let url: URL
    let kind: FileKind
    var size: CGFloat = 96
    @State private var image: UIImage?
    @State private var isThumbnail = false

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
            } else {
                Image(systemName: kind == .folder ? "folder.fill" : "doc.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(kind == .folder ? Color(red: 0.42, green: 0.73, blue: 0.93) : Color(white: 0.92))
                    .padding(size * 0.08)
            }
        }
        .frame(width: size, height: size, alignment: .bottom)
        .task(id: url) {
            image = nil
            isThumbnail = false
            if let (img, thumb) = await Self.systemIcon(for: url, isFolder: kind == .folder, size: size) {
                image = img
                isThumbnail = thumb
            }
        }
    }

    /// Icona fornita da iOS, la stessa che mostra l'app File: anteprima (immagini, PDF, video…)
    /// oppure icona di sistema del tipo di file o della cartella.
    @MainActor
    static func systemIcon(for url: URL, isFolder: Bool, size: CGFloat) async -> (UIImage, Bool)? {
        let scale = UIScreen.main.scale
        let box = CGSize(width: size, height: size)
        // Le cartelle non hanno anteprima: si chiede direttamente l'icona di sistema.
        let types: QLThumbnailGenerator.Request.RepresentationTypes = isFolder ? .icon : .all
        let req = QLThumbnailGenerator.Request(fileAt: url, size: box, scale: scale, representationTypes: types)
        req.iconMode = isFolder
        if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) {
            return (rep.uiImage, rep.type == .thumbnail)
        }
        if !isFolder {
            let iconReq = QLThumbnailGenerator.Request(fileAt: url, size: box, scale: scale, representationTypes: .icon)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: iconReq) {
                return (rep.uiImage, false)
            }
        }
        // Ultima risorsa: icone di sistema del documento (la più grande disponibile).
        let icons = UIDocumentInteractionController(url: url).icons
        if let best = icons.max(by: { $0.size.width < $1.size.width }), best.size.width >= 32 {
            return (best, false)
        }
        return nil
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
                            .foregroundStyle(selected ? Color.white : Color.secondary, selected ? Color.accentColor : Color.clear)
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
