import Foundation
import AppleArchive
import System

/// Formati in cui iZeta sa creare archivi.
enum CreateFormat: String, CaseIterable, Identifiable, Codable {
    case zip, sevenZip, tar, tarGz, tarBz2, tarXz, tarZst, tarLz4, appleArchive, gzip, bzip2, xz, zstd, lz4, lzfse

    var id: String { rawValue }

    var label: String {
        switch self {
        case .zip: return "ZIP"
        case .sevenZip: return "7Z"
        case .tar: return "TAR"
        case .tarGz: return "TAR.GZ"
        case .tarBz2: return "TAR.BZ2"
        case .tarXz: return "TAR.XZ"
        case .tarZst: return "TAR.ZST"
        case .tarLz4: return "TAR.LZ4"
        case .appleArchive: return "Apple Archive"
        case .gzip: return "GZip (file singolo)"
        case .bzip2: return "BZip2 (file singolo)"
        case .xz: return "XZ (file singolo)"
        case .zstd: return "Zstandard (file singolo)"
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
        case .tarZst: return "tar.zst"
        case .tarLz4: return "tar.lz4"
        case .appleArchive: return "aar"
        case .gzip: return "gz"
        case .bzip2: return "bz2"
        case .xz: return "xz"
        case .zstd: return "zst"
        case .lz4: return "lz4"
        case .lzfse: return "lzfse"
        }
    }

    var summary: String {
        switch self {
        case .zip: return "Universale, apribile ovunque. Supporta la password."
        case .sevenZip: return "Compressione LZMA2 fortissima. Password AES-256, anche sui nomi dei file. Le cartelle vuote non vengono incluse."
        case .tar: return "Contenitore senza compressione, conserva permessi e date."
        case .tarGz: return "Standard su Linux e macOS, veloce."
        case .tarBz2: return "Compressione più forte di GZip, più lenta."
        case .tarXz: return "Massima compressione (LZMA2)."
        case .tarZst: return "Zstandard: vicino a XZ, ma molto più veloce. Usato da Linux recenti."
        case .tarLz4: return "Velocissimo, compressione leggera."
        case .appleArchive: return "Formato nativo Apple con LZFSE."
        default: return "Comprime un solo file."
        }
    }

    var singleFileOnly: Bool { [.gzip, .bzip2, .xz, .zstd, .lz4, .lzfse].contains(self) }
    var supportsPassword: Bool { self == .zip || self == .sevenZip }
    /// Formati con livello di compressione regolabile.
    var supportsLevel: Bool {
        switch self {
        case .zip, .sevenZip, .tarGz, .tarBz2, .tarXz, .tarZst, .gzip, .bzip2, .xz, .zstd: return true
        default: return false
        }
    }

    var streamFormat: ArchiveFormat? {
        switch self {
        case .tarGz, .gzip: return .gzip
        case .tarBz2, .bzip2: return .bzip2
        case .tarXz, .xz: return .xz
        case .tarZst, .zstd: return .zstd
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
    var level: CompressionLevel = .normal
    /// Divide l'archivio in parti ".001", ".002"… di questa dimensione (0 = file unico).
    var volumeSize: Int64 = 0
    /// 7z con password: cifra anche l'elenco dei file (senza password non si vedono nemmeno i nomi).
    var encryptFileNames = true
}

enum ArchiveCreator {
    static func isSystemJunk(_ name: String) -> Bool {
        name == ".DS_Store" || name == "__MACOSX" || name.hasPrefix("._") || name == "Thumbs.db" || name == "desktop.ini"
            || name == ".Spotlight-V100" || name == ".Trashes" || name == ".fseventsd"
    }

    /// Vero se il percorso passa da un file o una cartella di sistema (__MACOSX, ._*, .DS_Store…).
    static func isJunkPath(_ path: String) -> Bool {
        path.split(separator: "/").contains { isSystemJunk(String($0)) }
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
                while let u = en?.nextObject() as? URL {
                    if options.excludeSystemFiles && isSystemJunk(u.lastPathComponent) {
                        en?.skipDescendants()
                        continue
                    }
                    let uv = try? u.resourceValues(forKeys: Set(keys))
                    let rel = "/" + (CanonicalPath.relative(u, to: src) ?? u.lastPathComponent)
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

    /// Crea l'archivio e, se richiesto, lo divide in parti. Restituisce i file prodotti.
    @discardableResult
    static func createVolumes(from sources: [URL], to destination: URL, options: CreateOptions, progress: ArchiveProgress) throws -> [URL] {
        guard options.volumeSize > 0 else {
            try create(from: sources, to: destination, options: options, progress: progress)
            return [destination]
        }
        guard !FileManager.default.fileExists(atPath: destination.path + ".001") else {
            throw ArchiveError.io("Esiste già «\(destination.lastPathComponent).001».")
        }
        try create(from: sources, to: destination, options: options, progress: progress.portion(0, 0.8))
        let size = ((try? FileManager.default.attributesOfItem(atPath: destination.path))?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > options.volumeSize else { return [destination] }
        defer { try? FileManager.default.removeItem(at: destination) }
        return try Volumes.split(destination, partSize: options.volumeSize, progress: progress.portion(0.8, 1))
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
            let w = try ZipWriter(url: destination, method: options.method, level: options.level,
                                  password: options.password.isEmpty ? nil : options.password, encryption: options.encryption)
            for it in items {
                try progress.check()
                progress.update(Double(done) / total, it.url.lastPathComponent)
                let mtime = (try? it.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                if it.isDirectory {
                    try w.addDirectory(name: it.name, modified: mtime)
                } else if it.isSymlink {
                    if let target = try? fm.destinationOfSymbolicLink(atPath: it.url.path) {
                        try w.addSymlink(name: it.name, target: target, modified: mtime)
                    }
                } else {
                    try w.addFile(at: it.url, name: it.name, progress: progress) { n in
                        done += Int64(n)
                        progress.update(Double(done) / total)
                    }
                }
            }
            try w.finish(comment: options.comment)

        case .sevenZip:
            // Il motore 7z registra solo i file: le cartelle vengono ricreate dai percorsi,
            // quelle vuote non sono incluse.
            let entries = collect(sources, options: options).filter { !$0.isDirectory && !$0.isSymlink }.map { ($0.url, $0.name) }
            guard !entries.isEmpty else { throw ArchiveError.io("non c'è niente da comprimere") }
            try SevenZipEngine.create(destination, entries: entries,
                                      password: options.password.isEmpty ? nil : options.password,
                                      encryptNames: options.encryptFileNames, level: UInt8(options.level.pick(1, 5, 9)),
                                      solid: true, progress: progress)
            progress.update(1)

        case .tar, .tarGz, .tarBz2, .tarXz, .tarZst, .tarLz4:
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
                try StreamCodecs.compress(sf, from: tarURL, to: destination, level: options.level, progress: progress.portion(0.5, 1))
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

        case .gzip, .bzip2, .xz, .zstd, .lz4, .lzfse:
            guard sources.count == 1, (try? sources[0].resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true else {
                throw ArchiveError.unsupported("questo formato comprime un solo file: usa TAR.\(options.format.fileExtension.uppercased()) per cartelle")
            }
            try StreamCodecs.compress(options.format.streamFormat!, from: sources[0], to: destination, level: options.level, progress: progress)
        }
    }
}
