import Foundation
import UniformTypeIdentifiers

/// Regola fissa su quali icone chiedere a iOS, decisa dal tipo del file e non dall'immagine.
///
/// Sui dispositivi reali iOS restituisce un quadrato grigio (segnaposto) per i tipi che non
/// conosce o che sono app/pacchetti (.ipa, .conf, estensioni non dichiarate…), sia come icona sia
/// come anteprima. Per questi tipi iZeta non chiede nulla a iOS e mostra l'icona di documento
/// generico, la pagina bianca con l'angolo piegato che l'app File usa per i tipi senza icona.
enum IconPolicy {
    /// Estensioni per cui iOS non ha un'icona propria (o dà il segnaposto delle app).
    static let genericExtensions: Set<String> = [
        "ipa", "app", "appex", "framework", "dylib", "xcarchive", "apk", "xapk", "aab", "deb", "rpm",
        "conf", "cfg", "config", "ini", "env", "properties", "mobileconfig", "mobileprovision",
        "provisionprofile", "entitlements", "bin", "dat", "exe", "msi", "so", "o", "a",
    ]

    /// Tipi il cui contenuto iOS sa disegnare come anteprima (come nell'app File).
    private static let previewable: [UTType] = [
        .image, .movie, .video, .pdf, .text, .rtf, .rtfd, .flatRTFD, .presentation, .spreadsheet,
        .usdz, .realityFile, .threeDContent, .epub,
    ]

    private static func type(of url: URL) -> UTType? {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }
        return UTType(filenameExtension: ext)
    }

    /// true: iOS non ha un'icona vera per questo file; si usa la pagina bianca generica.
    static func usesGenericDocument(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext.isEmpty || genericExtensions.contains(ext) { return true }
        guard let t = type(of: url), !t.isDynamic else { return true }
        // niente .package/.bundle: anche i documenti di Pages, Numbers e Keynote lo sono
        let appLike: [UTType] = [.application, .applicationBundle, .applicationExtension, .executable,
                                 .framework, .unixExecutable]
        return appLike.contains { t.conforms(to: $0) }
    }

    /// true: si può chiedere a iOS l'anteprima del contenuto.
    static func allowsThumbnail(_ url: URL) -> Bool {
        guard !usesGenericDocument(url), let t = type(of: url) else { return false }
        return previewable.contains { t.conforms(to: $0) }
    }
}
