import Foundation

/// CPIO "newc" (070701/070702) e "odc" (070707).
final class CPIOReader: ArchiveReader {
    let format: ArchiveFormat = .cpio
    private(set) var entries: [ArchiveEntry] = []
    private var offsets: [Int: UInt64] = [:]
    private let file: RandomAccessFile

    init(url: URL) throws {
        file = try RandomAccessFile(url: url)
        var pos: UInt64 = 0
        while pos + 76 <= file.size {
            let magic = String(decoding: try file.read(at: pos, count: 6), as: UTF8.self)
            let isNewc = magic == "070701" || magic == "070702"
            guard isNewc || magic == "070707" else {
                if entries.isEmpty { throw ArchiveError.unsupported("variante CPIO binaria") }
                break
            }
            let headerLen = isNewc ? 110 : 76
            guard pos + UInt64(headerLen) <= file.size else { break }
            let h = String(decoding: try file.read(at: pos, count: headerLen), as: UTF8.self)
            func field(_ start: Int, _ len: Int) -> UInt64 {
                let s = h.dropFirst(start).prefix(len)
                return UInt64(s, radix: isNewc ? 16 : 8) ?? 0
            }
            let mode, mtime, nameSize, fileSize: UInt64
            if isNewc {
                mode = field(14, 8); mtime = field(46, 8); fileSize = field(54, 8); nameSize = field(94, 8)
            } else {
                mode = field(18, 6); mtime = field(48, 11); nameSize = field(59, 6); fileSize = field(65, 11)
            }
            let namePos = pos + UInt64(headerLen)
            let rawName = try file.read(at: namePos, count: Int(nameSize))
            let name = String(decoding: rawName.prefix { $0 != 0 }, as: UTF8.self)
            var dataPos = namePos + nameSize
            if isNewc { dataPos = (dataPos + 3) & ~3 }
            var next = dataPos + fileSize
            if isNewc { next = (next + 3) & ~3 }
            if name == "TRAILER!!!" { break }
            let type = mode & 0o170000
            let path = ArchiveEntry.normalize(name)
            if !path.isEmpty && (type == 0o100000 || type == 0o040000 || type == 0o120000) {
                let id = entries.count
                var e = ArchiveEntry(id: id, path: path, isDirectory: type == 0o040000, size: type == 0o100000 ? Int64(fileSize) : 0)
                e.modified = Date(timeIntervalSince1970: TimeInterval(mtime))
                e.permissions = UInt16(mode & 0o7777)
                if type == 0o120000 {
                    e.isSymlink = true
                    e.linkTarget = String(decoding: try file.read(at: dataPos, count: Int(min(fileSize, 4096))), as: UTF8.self)
                }
                offsets[id] = dataPos
                entries.append(e)
            }
            pos = next
        }
    }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        guard !entry.isDirectory, !entry.isSymlink, let off = offsets[entry.id] else { return }
        try streamRange(file, from: off, length: UInt64(entry.size), progress: progress, sink: sink)
    }
}

/// Copia un intervallo di un file a blocchi da 1 MB.
func streamRange(_ file: RandomAccessFile, from off: UInt64, length: UInt64, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
    var remaining = length
    try file.handle.seek(toOffset: off)
    while remaining > 0 {
        try progress.check()
        let n = Int(min(remaining, 1 << 20))
        guard let d = try file.handle.read(upToCount: n), d.count == n else { throw ArchiveError.corrupted("fine del file inattesa") }
        remaining -= UInt64(n)
        try sink(d)
    }
}
