import Foundation
import AppleArchive
import System

/// Formati in cui iZeta sa creare archivi.
enum CreateFormat: String, CaseIterable, Identifiable, Codable {
    case zip, sevenZip, tar, tarGz, tarBz2, tarXz, tarLz4, appleArchive, gzip, bzip2, xz, lz4, lzfse

    var id: String { rawValue }

    var label: String {
        switch self {
        case .zip: return "ZIP"
        case .sevenZip: return "7Z"
        case .tar: return "TAR"
        case .tarGz: return "TAR.GZ"
        case .tarBz2: return "TAR.BZ2"
        case .tarXz: return "TAR.XZ"
        case .tarLz4: return "TAR.LZ4"
        case .appleArchive: return "Apple Archive"
        case .gzip: return "GZip (file singolo)"
        case .bzip2: return "BZip2 (file singolo)"
        case .xz: return "XZ (file singolo)"
        case .lz4: return "LZ4 (file singolo)"
        case .lzfse: return "LZFSE (file singolo)"
        }
    }

    var fileExtension: String {
        switch self {
        case .zip: return "zip"
        case .sevenZip: return "7z"
        case .tar: return "tar"
        case .tarGz: return "tar.gz"
        case .tarBz2: return "tar.bz2"
        case .tarXz: return "tar.xz"
        case .tarLz4: return "tar.lz4"
        case .appleArchive: return "aar"
        case .gzip: return "gz"
        case .bzip2: return "bz2"
        case .xz: return "xz"
        case .lz4: return "lz4"
        case .lzfse: return "lzfse"
        }
    }

    var summary: String {
        switch self {
        case .zip: return "Universale, apribile ovunque. Supporta la password."
        case .sevenZip: return "Compressione LZMA2 fortissima. Password AES-256, anche sui nomi dei file."
        case .tar: return "Contenitore senza compressione, conserva permessi e date."
        case .tarGz: return "Standard su Linux e macOS, veloce."
        case .tarBz2: return "Compressione più forte di GZip, più lenta."
        case .tarXz: return "Massima compressione (LZMA2)."
        case .tarLz4: return "Velocissimo, compressione leggera."
        case .appleArchive: return "Formato nativo Apple con LZFSE."
        default: return "Comprime un solo file."
        }
    }

    var singleFileOnly: Bool { [.gzip, .bzip2, .xz, .lz4, .lzfse].contains(self) }
    var supportsPassword: Bool { self == .zip || self == .sevenZip }
    var supportsLevel: Bool { self == .zip }

    var streamFormat: ArchiveFormat? {
        switch self {
        case .tarGz, .gzip: return .gzip
        case .tarBz2, .bzip2: return .bzip2
        case .tarXz, .xz: return .xz
        case .tarLz4, .lz4: return .lz4
        case .lzfse: return .lzfse
        default: return nil
        }
    }
}

struct CreateOptions {
    var format: CreateFormat = .zip
    var method: ZipWriter.Method = .deflate
    var password: String = ""
    var encryption: ZipWriter.Encryption = .aes256
    /// Esclude .DS_Store, __MACOSX, ._*, Thumbs.db
    var excludeSystemFiles = true
    var comment = ""
    /// 7z: livello LZMA2 da 1 (veloce) a 9 (massimo).
    var sevenZipLevel: UInt8 = 5
    /// 7z con password: cifra anche l'elenco dei file (senza password non si vedono nemmeno i nomi).
    var encryptFileNames = true
}

enum ArchiveCreator {
    static func isSystemJunk(_ name: String) -> Bool {
        name == ".DS_Store" || name == "__MACOSX" || name.hasPrefix("._") || name == "Thumbs.db" || name == "desktop.ini"
            || name == ".Spotlight-V100" || name == ".Trashes" || name == ".fseventsd"
    }

    private struct Item {
        let url: URL
        let name: String
        let isDirectory: Bool
        let isSymlink: Bool
        let size: Int64
    }

    /// Raccoglie i file da archiviare con i nomi relativi (le cartelle selezionate restano cartelle).
    private static func collect(_ sources: [URL], options: CreateOptions) -> [Item] {
        var items: [Item] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey]
        for src in sources {
            let v = try? src.resourceValues(forKeys: Set(keys))
            let baseName = src.lastPathComponent
            if v?.isDirectory == true {
                items.append(Item(url: src, name: baseName, isDirectory: true, isSymlink: false, size: 0))
                let en = FileManager.default.enumerator(at: src, includingPropertiesForKeys: keys, options: []) { _, _ in true }
                let base = src.standardizedFileURL.path
                while let u = en?.nextObject() as? URL {
                    if options.excludeSystemFiles && isSystemJunk(u.lastPathComponent) {
                        en?.skipDescendants()
                        continue
                    }
                    let uv = try? u.resourceValues(forKeys: Set(keys))
                    let full = u.standardizedFileURL.path
                    let rel = full.hasPrefix(base) ? String(full.dropFirst(base.count)) : "/" + u.lastPathComponent
                    items.append(Item(url: u, name: baseName + rel, isDirectory: uv?.isDirectory == true && uv?.isSymbolicLink != true,
                                      isSymlink: uv?.isSymbolicLink == true, size: Int64(uv?.fileSize ?? 0)))
                }
            } else {
                items.append(Item(url: src, name: baseName, isDirectory: false, isSymlink: v?.isSymbolicLink == true,
                                  size: Int64(v?.fileSize ?? 0)))
            }
        }
        return items
    }

    /// Crea l'archivio in `destination` (percorso completo con estensione).
    static func create(from sources: [URL], to destination: URL, options: CreateOptions, progress: ArchiveProgress) throws {
        do {
            try createUnchecked(from: sources, to: destination, options: options, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func createUnchecked(from sources: [URL], to destination: URL, options: CreateOptions, progress: ArchiveProgress) throws {
        let fm = FileManager.default
        switch options.format {
        case .zip:
            let items = collect(sources, options: options)
            let total = Double(max(1, items.reduce(Int64(0)) { $0 + $1.size }))
            var done: Int64 = 0
            let w = try ZipWriter(url: destination, method: options.method,
                                  password: options.password.isEmpty ? nil : options.password, encryption: options.encryption)
            for it in items {
                try progress.check()
                progress.update(Double(done) / total, it.url.lastPathComponent)
                let mtime = (try? it.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                if it.isDirectory {
                    try w.addDirectory(name: it.name, modified: mtime)
                } else if it.isSymlink {
                    continue
                } else {
                    try w.addFile(at: it.url, name: it.name, progress: progress) { n in
                        done += Int64(n)
                        progress.update(Double(done) / total)
                    }
                }
            }
            try w.finish(comment: options.comment)

        case .sevenZip:
            let items = collect(sources, options: options)
            // cartelle che contengono qualcosa: le altre vanno aggiunte esplicitamente per non perderle
            var parents = Set<String>()
            for it in items {
                var p = (it.name as NSString).deletingLastPathComponent
                while !p.isEmpty, p != "/", parents.insert(p).inserted { p = (p as NSString).deletingLastPathComponent }
            }
            var entries: [(URL, String)] = []
            for it in items where !it.isSymlink {
                if it.isDirectory {
                    let empty = (try? fm.contentsOfDirectory(atPath: it.url.path))?.isEmpty ?? false
                    if !parents.contains(it.name) && empty { entries.append((it.url, it.name)) }
                } else {
                    entries.append((it.url, it.name))
                }
            }
            guard !entries.isEmpty else { throw ArchiveError.io("non c'è niente da comprimere") }
            try SevenZipEngine.create(destination, entries: entries,
                                      password: options.password.isEmpty ? nil : options.password,
                                      encryptNames: options.encryptFileNames, level: options.sevenZipLevel,
                                      solid: true, progress: progress)
            progress.update(1)

        case .tar, .tarGz, .tarBz2, .tarXz, .tarLz4:
            let tarURL = options.format == .tar ? destination : Workspace.temp.appendingPathComponent(UUID().uuidString + ".tar")
            defer { if tarURL != destination { try? fm.removeItem(at: tarURL) } }
            let items = collect(sources, options: options)
            let total = Double(max(1, items.reduce(Int64(0)) { $0 + $1.size }))
            var done: Int64 = 0
            let w = try TarWriter(url: tarURL)
            for it in items {
                try progress.check()
                progress.update(Double(done) / total * (options.format == .tar ? 1 : 0.5), it.url.lastPathComponent)
                let mtime = (try? it.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                if it.isDirectory {
                    try w.addDirectory(name: it.name, modified: mtime)
                } else if it.isSymlink {
                    if let target = try? fm.destinationOfSymbolicLink(atPath: it.url.path) {
                        try w.addSymlink(name: it.name, target: target, modified: mtime)
                    }
                } else {
                    try w.addFile(at: it.url, name: it.name, progress: progress) { n in done += Int64(n) }
                }
            }
            try w.finish()
            if let sf = options.format.streamFormat {
                let sub = ArchiveProgress()
                sub.onUpdate = { f, _ in progress.update(0.5 + f / 2) }
                try StreamCodecs.compress(sf, from: tarURL, to: destination, progress: sub)
            }

        case .appleArchive:
            // le selezioni multiple vengono raccolte in una cartella temporanea (copie leggere APFS)
            var root: URL
            var cleanup: URL?
            if sources.count == 1, (try? sources[0].resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                root = sources[0]
            } else {
                root = Workspace.temp.appendingPathComponent("aar-src-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                for s in sources { try fm.copyItem(at: s, to: root.appendingPathComponent(s.lastPathComponent)) }
                cleanup = root
            }
            defer { if let cleanup { try? fm.removeItem(at: cleanup) } }
            progress.update(0.1, root.lastPathComponent)
            guard let file = ArchiveByteStream.fileStream(path: FilePath(destination.path), mode: .writeOnly,
                                                          options: [.create, .truncate],
                                                          permissions: FilePermissions(rawValue: 0o644)) else {
                throw ArchiveError.io("impossibile creare l'archivio")
            }
            defer { try? file.close() }
            guard let compress = ArchiveByteStream.compressionStream(using: .lzfse, writingTo: file) else {
                throw ArchiveError.io("compressione LZFSE non disponibile")
            }
            defer { try? compress.close() }
            guard let encode = ArchiveStream.encodeStream(writingTo: compress) else {
                throw ArchiveError.io("impossibile scrivere l'archivio")
            }
            defer { try? encode.close() }
            guard let keys = ArchiveHeader.FieldKeySet("TYP,PAT,LNK,DEV,DAT,UID,GID,MOD,FLG,MTM,BTM,CTM") else {
                throw ArchiveError.io("chiavi Apple Archive non valide")
            }
            try encode.writeDirectoryContents(archiveFrom: FilePath(root.path), keySet: keys)
            progress.update(1)

        case .gzip, .bzip2, .xz, .lz4, .lzfse:
            guard sources.count == 1, (try? sources[0].resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true else {
                throw ArchiveError.unsupported("questo formato comprime un solo file: usa TAR.\(options.format.fileExtension.uppercased()) per cartelle")
            }
            try StreamCodecs.compress(options.format.streamFormat!, from: sources[0], to: destination, progress: progress)
        }
    }
}
