import UIKit

/// Icona di un'app contenuta in un pacchetto .ipa: i PNG `AppIcon…`/`Icon…` presenti nella cartella
/// `Payload/<Nome>.app/` (Xcode li copia lì accanto all'Assets.car). iOS decodifica anche i PNG
/// ottimizzati da Xcode (formato CgBI). Restituisce nil se il pacchetto non contiene icone.
enum AppPackageIcon {
    private static let cache = NSCache<NSString, UIImage>()
    private static let missing = NSCache<NSString, NSNumber>()

    static func icon(for url: URL) -> UIImage? {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?
            .timeIntervalSinceReferenceDate ?? 0
        let key = "\(url.path)|\(mtime)" as NSString
        if let img = cache.object(forKey: key) { return img }
        if missing.object(forKey: key) != nil { return nil }
        let img = extract(url)
        if let img { cache.setObject(img, forKey: key) } else { missing.setObject(1, forKey: key) }
        return img
    }

    private static func extract(_ url: URL) -> UIImage? {
        guard let reader = try? ZipArchiveReader(url: url) else { return nil }
        // file direttamente dentro Payload/<Nome>.app/
        let candidates = reader.entries.filter { e in
            guard !e.isDirectory, e.size > 0, e.size < 4 << 20 else { return false }
            let parts = e.path.split(separator: "/")
            guard parts.count == 3, parts[0] == "Payload", parts[1].hasSuffix(".app") else { return false }
            let name = parts[2].lowercased()
            return name.hasSuffix(".png") && (name.hasPrefix("appicon") || name.hasPrefix("icon"))
        }
        // la più grande è la più nitida (es. AppIcon60x60@3x.png); le varianti iPad vanno bene lo stesso
        for entry in candidates.sorted(by: { $0.size > $1.size }) {
            guard let data = try? reader.data(of: entry, password: nil, limit: 4 << 20),
                  let image = UIImage(data: data), image.size.width >= 20 else { continue }
            return masked(image)
        }
        return nil
    }

    /// Le icone nel pacchetto sono quadrate: si applicano gli angoli arrotondati delle icone iOS.
    private static func masked(_ image: UIImage) -> UIImage {
        let side = max(image.size.width * image.scale, image.size.height * image.scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { _ in
            UIBezierPath(roundedRect: rect, cornerRadius: side * 0.225).addClip()
            image.draw(in: rect)
        }
    }
}
