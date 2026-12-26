import Foundation
import UniformTypeIdentifiers
import SwiftUI

/// Categoria di un file: icona, colore e visualizzatore da usare.
enum FileKind: String, CaseIterable {
    case folder, archive, image, video, audio, pdf, text, code, markdown, json, csv, web, document, spreadsheet,
         presentation, ebook, font, model3D, app, disk, plist, database, other

    static func of(_ url: URL, isDirectory: Bool = false) -> FileKind {
        if isDirectory { return .folder }
        let ext = url.pathExtension.lowercased()
        if ArchiveService.isArchive(url) { return ext == "ipa" || ext == "apk" || ext == "xapk" || ext == "aab" ? .app : (ext == "iso" ? .disk : .archive) }
        switch ext {
        case "md", "markdown", "mdown": return .markdown
        case "json", "geojson", "jsonl", "ndjson": return .json
        case "csv", "tsv": return .csv
        case "html", "htm", "xhtml", "webarchive", "mht": return .web
        case "plist", "mobileprovision", "entitlements": return .plist
        case "db", "sqlite", "sqlite3": return .database
        case "epub", "mobi", "azw", "azw3", "fb2", "cbz", "cbr", "cb7": return .ebook
        case "ttf", "otf", "woff", "woff2", "ttc": return .font
        case "usdz", "usd", "usda", "reality", "obj", "stl", "ply", "dae", "scn", "glb", "gltf", "3mf": return .model3D
        case "dmg", "img", "vhd", "vmdk", "bin", "cue": return .disk
        case "swift", "c", "h", "m", "mm", "cpp", "hpp", "cc", "cs", "java", "kt", "kts", "py", "rb", "js", "mjs", "ts",
             "tsx", "jsx", "go", "rs", "php", "sh", "bash", "zsh", "fish", "ps1", "bat", "cmd", "lua", "pl", "r", "dart",
             "scala", "sql", "css", "scss", "sass", "less", "xml", "yml", "yaml", "toml", "ini", "cfg", "conf", "gradle",
             "vue", "svelte", "asm", "s", "makefile", "cmake", "dockerfile", "env", "gitignore", "properties", "smali",
             "tex", "srt", "vtt", "ass", "log", "patch", "diff":
            return ext == "log" || ext == "srt" || ext == "vtt" || ext == "ass" ? .text : .code
        case "docx", "doc", "pages", "rtf", "rtfd", "odt", "wpd": return .document
        case "xlsx", "xls", "numbers", "ods": return .spreadsheet
        case "pptx", "ppt", "key", "odp": return .presentation
        default: break
        }
        guard let t = UTType(filenameExtension: ext) else {
            return ext.isEmpty ? .other : .other
        }
        if t.conforms(to: .pdf) { return .pdf }
        if t.conforms(to: .image) { return .image }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
        if t.conforms(to: .audio) { return .audio }
        if t.conforms(to: .sourceCode) { return .code }
        if t.conforms(to: .text) { return .text }
        return .other
    }

    var symbol: String {
        switch self {
        case .folder: return "folder.fill"
        case .archive: return "doc.zipper"
        case .image: return "photo.fill"
        case .video: return "film.fill"
        case .audio: return "music.note"
        case .pdf: return "doc.richtext.fill"
        case .text: return "doc.text.fill"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .markdown: return "text.alignleft"
        case .json: return "curlybraces"
        case .csv: return "tablecells.fill"
        case .web: return "globe"
        case .document: return "doc.fill"
        case .spreadsheet: return "tablecells"
        case .presentation: return "rectangle.on.rectangle.angled"
        case .ebook: return "book.closed.fill"
        case .font: return "textformat"
        case .model3D: return "cube.fill"
        case .app: return "app.badge.fill"
        case .disk: return "opticaldisc.fill"
        case .plist: return "list.bullet.rectangle.fill"
        case .database: return "cylinder.split.1x2.fill"
        case .other: return "doc.fill"
        }
    }

    var tint: Color {
        switch self {
        case .folder: return Color(red: 0.36, green: 0.62, blue: 0.98)
        case .archive, .disk: return Color(red: 0.96, green: 0.70, blue: 0.25)
        case .image: return Color(red: 0.30, green: 0.78, blue: 0.55)
        case .video: return Color(red: 0.93, green: 0.36, blue: 0.42)
        case .audio: return Color(red: 0.98, green: 0.40, blue: 0.62)
        case .pdf: return Color(red: 0.92, green: 0.30, blue: 0.27)
        case .code, .json, .plist: return Color(red: 0.55, green: 0.50, blue: 0.98)
        case .text, .markdown: return Color(red: 0.55, green: 0.62, blue: 0.70)
        case .csv, .spreadsheet: return Color(red: 0.20, green: 0.70, blue: 0.40)
        case .presentation: return Color(red: 0.98, green: 0.55, blue: 0.25)
        case .document: return Color(red: 0.25, green: 0.50, blue: 0.92)
        case .web: return Color(red: 0.25, green: 0.72, blue: 0.86)
        case .ebook: return Color(red: 0.80, green: 0.55, blue: 0.35)
        case .font: return Color(red: 0.70, green: 0.70, blue: 0.75)
        case .model3D: return Color(red: 0.45, green: 0.80, blue: 0.90)
        case .app: return Color(red: 0.40, green: 0.55, blue: 0.95)
        case .database: return Color(red: 0.60, green: 0.45, blue: 0.85)
        case .other: return Color.gray
        }
    }

    /// Visualizzatori interni con modifica (gli altri usano Quick Look).
    var isEditableText: Bool { [.text, .code, .markdown, .json, .csv, .plist].contains(self) }
}

extension ArchiveService {
    /// Come `isArchive`, ma guarda anche il contenuto dei file senza estensione nota
    /// (per esempio "Payload" nei pacchetti .pkg o "Content" negli .xip).
    static func isArchiveContent(_ url: URL) -> Bool {
        if isArchive(url) { return true }
        guard url.pathExtension.isEmpty || FileKind.of(url) == .other, let format = ArchiveFormat.sniff(url) else { return false }
        // firme di uno o due byte: troppo poco per decidere senza l'estensione
        return ![.zlib, .lzma, .unixCompress].contains(format)
    }
}
