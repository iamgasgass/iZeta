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

struct FileGridCell: View {
    let item: FileItem
    var selected: Bool? = nil

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                FileThumbnail(url: item.url, kind: item.kind, size: 68)
                if let selected {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? Color.glassInk : Color.secondary)
                        .background(Circle().fill(.ultraThinMaterial))
                        .offset(x: 8, y: -8)
                }
            }
            Text(item.name)
                .font(.system(.caption, design: .rounded, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
            Text(item.isDirectory ? "\(item.childCount ?? 0) elementi" : item.size.byteString)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 150)
        .liquidGlassCard(cornerRadius: 22, borderOpacity: 0.11, shadow: false)
    }
}
