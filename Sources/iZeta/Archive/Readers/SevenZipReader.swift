import Foundation
import SWCompression

/// 7-Zip (LZMA, LZMA2, BZip2, Deflate, Copy) tramite SWCompression.
/// I dati vengono decompressi alla prima lettura e conservati per le estrazioni successive.
final class SevenZipReader: ArchiveReader {
    let format: ArchiveFormat = .sevenZip
    private(set) var entries: [ArchiveEntry] = []
    private let url: URL
    private var cache: [String: Data]?

    init(url: URL) throws {
        self.url = url
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let infos: [SevenZipEntryInfo]
        do {
            infos = try SevenZipContainer.info(container: data)
        } catch SevenZipError.encryptionNotSupported {
            throw ArchiveError.unsupported("archivi 7z cifrati con AES (apribili con altre app 7-Zip)")
        } catch {
            throw ArchiveError.corrupted("\(error)")
        }
        var seen = Set<String>()
        for info in infos where !info.isAnti {
            let p = ArchiveEntry.normalize(info.name)
            guard !p.isEmpty, !seen.contains(p) else { continue }
            seen.insert(p)
            let isDir = info.type == .directory
            var e = ArchiveEntry(id: entries.count, path: p, isDirectory: isDir, size: Int64(info.size ?? 0))
            e.modified = info.modificationTime
            e.crc = info.crc
            e.isSymlink = info.type == .symbolicLink
            e.permissions = info.permissions.map { UInt16(truncatingIfNeeded: $0.rawValue) }
            e.method = isDir ? nil : "7z"
            entries.append(e)
        }
    }

    private func loadAll() throws -> [String: Data] {
        if let cache { return cache }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var map: [String: Data] = [:]
        do {
            for e in try SevenZipContainer.open(container: data) {
                if let d = e.data { map[ArchiveEntry.normalize(e.info.name)] = d }
            }
        } catch SevenZipError.encryptionNotSupported {
            throw ArchiveError.unsupported("archivi 7z cifrati")
        } catch let e as SevenZipError {
            throw ArchiveError.corrupted("7z: \(e)")
        }
        cache = map
        return map
    }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        guard !entry.isDirectory else { return }
        try progress.check()
        let map = try loadAll()
        guard let d = map[entry.path] else {
            if entry.size == 0 { return }
            throw ArchiveError.corrupted("dati mancanti per «\(entry.name)»")
        }
        if let crc = entry.crc, CRC32.checksum(d) != crc { throw ArchiveError.crcMismatch(entry.name) }
        var off = 0
        while off < d.count {
            try progress.check()
            let n = min(1 << 20, d.count - off)
            try sink(d.subdata(in: (d.startIndex + off)..<(d.startIndex + off + n)))
            off += n
        }
    }
}
