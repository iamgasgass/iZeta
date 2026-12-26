import Foundation

final class ZipArchiveReader: ArchiveReader {
    let format: ArchiveFormat = .zip
    let zip: ZipReader
    let entries: [ArchiveEntry]
    private var records: [Int: ZipEntryRecord] = [:]

    var comment: String? { zip.comment.isEmpty ? nil : zip.comment }

    init(url: URL, encoding: String.Encoding? = nil, partStarts: [UInt64]? = nil) throws {
        zip = try ZipReader(url: url, legacyEncoding: encoding, partStarts: partStarts)
        var list: [ArchiveEntry] = []
        var seen = Set<String>()
        for (i, r) in zip.entries.enumerated() {
            let p = ArchiveEntry.normalize(r.name)
            guard !p.isEmpty, !seen.contains(p) || !r.isDirectory else { continue }
            seen.insert(p)
            var e = ArchiveEntry(id: i, path: p, isDirectory: r.isDirectory, size: Int64(r.uncompressedSize))
            e.compressedSize = Int64(r.compressedSize)
            e.modified = r.modified
            e.isEncrypted = r.isEncrypted
            e.crc = r.aesStrength != nil && r.aesVendorVersion == 2 ? nil : r.crc
            e.method = r.isDirectory ? nil : r.methodName
            e.permissions = r.unixMode.map { $0 & 0o7777 }
            e.isSymlink = r.isSymlink
            records[i] = r
            list.append(e)
        }
        entries = list
    }

    func checkPassword(_ password: String) -> Bool { zip.checkPassword(password) }

    /// Voce originale della directory centrale (per la modifica dell'archivio).
    func record(for entry: ArchiveEntry) -> ZipEntryRecord? { records[entry.id] }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        guard let r = records[entry.id] else { return }
        try zip.extract(r, password: password, progress: { _ in try? progress.check() }) { d in
            try progress.check()
            try sink(d)
        }
    }

    /// Destinazione di un collegamento simbolico (memorizzata come contenuto).
    func linkTarget(_ entry: ArchiveEntry, password: String?) -> String? {
        guard let r = records[entry.id], r.isSymlink, let d = try? zip.extractData(r, password: password, limit: 4096) else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
