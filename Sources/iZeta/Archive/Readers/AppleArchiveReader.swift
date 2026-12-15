import Foundation
import AppleArchive
import System

/// Apple Archive (.aar/.yaa): il formato nativo di Apple (LZFSE, LZMA, LZ4, Zlib).
/// Viene espanso una volta in una cartella temporanea, poi letto da lì.
final class AppleArchiveReader: ArchiveReader {
    let format: ArchiveFormat = .appleArchive
    private(set) var entries: [ArchiveEntry] = []
    private let root: URL

    init(url: URL) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("aar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard let input = ArchiveByteStream.fileStream(path: FilePath(url.path), mode: .readOnly, options: [],
                                                        permissions: FilePermissions(rawValue: 0o644)) else {
            throw ArchiveError.io("impossibile aprire l'archivio")
        }
        defer { try? input.close() }
        guard let decompress = ArchiveByteStream.decompressionStream(readingFrom: input) else {
            throw ArchiveError.corrupted("flusso Apple Archive non valido")
        }
        defer { try? decompress.close() }
        guard let decode = ArchiveStream.decodeStream(readingFrom: decompress) else {
            throw ArchiveError.corrupted("intestazioni Apple Archive non valide")
        }
        defer { try? decode.close() }
        guard let extract = ArchiveStream.extractStream(extractingTo: FilePath(root.path),
                                                        flags: [.ignoreOperationNotPermitted]) else {
            throw ArchiveError.io("impossibile preparare l'estrazione")
        }
        defer { try? extract.close() }
        do {
            _ = try ArchiveStream.process(readingFrom: decode, writingTo: extract)
        } catch {
            throw ArchiveError.corrupted("Apple Archive: \(error.localizedDescription)")
        }
        entries = DirectoryListing.entries(of: root)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        guard !entry.isDirectory else { return }
        let f = try RandomAccessFile(url: root.appendingPathComponent(entry.path))
        try streamRange(f, from: 0, length: f.size, progress: progress, sink: sink)
    }
}

enum DirectoryListing {
    /// Elenca ricorsivamente una cartella come voci d'archivio.
    static func entries(of root: URL) -> [ArchiveEntry] {
        var out: [ArchiveEntry] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey]
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return out }
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        for case let u as URL in en {
            let v = try? u.resourceValues(forKeys: Set(keys))
            var rel = u.standardizedFileURL.resolvingSymlinksInPath().path
            if rel.hasPrefix(base) { rel = String(rel.dropFirst(base.count)) } else { rel = u.lastPathComponent }
            let p = ArchiveEntry.normalize(rel)
            guard !p.isEmpty else { continue }
            var e = ArchiveEntry(id: out.count, path: p, isDirectory: v?.isDirectory ?? false, size: Int64(v?.fileSize ?? 0))
            e.modified = v?.contentModificationDate
            e.isSymlink = v?.isSymbolicLink ?? false
            out.append(e)
        }
        return out
    }
}
