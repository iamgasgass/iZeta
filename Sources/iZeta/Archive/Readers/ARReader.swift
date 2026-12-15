import Foundation

/// Archivi "ar" (librerie .a e pacchetti .deb/.ipk), varianti GNU e BSD.
final class ARReader: ArchiveReader {
    let format: ArchiveFormat = .ar
    private(set) var entries: [ArchiveEntry] = []
    private var ranges: [Int: (UInt64, UInt64)] = [:]
    private let file: RandomAccessFile

    init(url: URL) throws {
        file = try RandomAccessFile(url: url)
        guard file.size >= 8, try file.read(at: 0, count: 8) == Data("!<arch>\n".utf8) else {
            throw ArchiveError.corrupted("firma AR mancante")
        }
        var pos: UInt64 = 8
        var gnuNames = Data()
        while pos + 60 <= file.size {
            let h = try file.read(at: pos, count: 60)
            func field(_ r: Range<Int>) -> String {
                String(decoding: h[r], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            }
            var name = field(0..<16)
            let mtime = Double(field(16..<28)) ?? 0
            let mode = UInt16(field(40..<48), radix: 8) ?? 0o644
            var size = UInt64(field(48..<58)) ?? 0
            var dataPos = pos + 60
            let next = dataPos + size + (size % 2)
            defer { pos = next }
            if name == "//" { gnuNames = try file.read(at: dataPos, count: Int(size)); continue }
            if name == "/" || name == "/SYM64/" || name.hasPrefix("__.SYMDEF") { continue }
            if name.hasPrefix("#1/"), let l = UInt64(name.dropFirst(3)) {
                name = String(decoding: try file.read(at: dataPos, count: Int(l)).prefix { $0 != 0 }, as: UTF8.self)
                dataPos += l
                size -= min(size, l)
                if name.hasPrefix("__.SYMDEF") { continue }
            } else if name.hasPrefix("/"), let off = Int(name.dropFirst()), off < gnuNames.count {
                let tail = gnuNames[(gnuNames.startIndex + off)...]
                let end = tail.firstIndex(of: 0x0A) ?? tail.endIndex
                name = String(decoding: tail[tail.startIndex..<end], as: UTF8.self)
            }
            if name.hasSuffix("/") { name.removeLast() }
            let id = entries.count
            var e = ArchiveEntry(id: id, path: ArchiveEntry.normalize(name), isDirectory: false, size: Int64(size))
            e.modified = Date(timeIntervalSince1970: mtime)
            e.permissions = mode & 0o7777
            entries.append(e)
            ranges[id] = (dataPos, size)
        }
    }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        guard let r = ranges[entry.id] else { return }
        try streamRange(file, from: r.0, length: r.1, progress: progress, sink: sink)
    }
}
