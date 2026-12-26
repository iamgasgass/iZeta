import Foundation

/// Un file compresso singolo (es. "documento.pdf.gz"): un'unica voce.
final class StreamReader: ArchiveReader {
    let format: ArchiveFormat
    let entries: [ArchiveEntry]
    private let url: URL

    init(url: URL, format: ArchiveFormat, innerName: String) {
        self.url = url
        self.format = format
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        var e = ArchiveEntry(id: 0, path: innerName, isDirectory: false, size: -1)
        e.compressedSize = (attrs?[.size] as? NSNumber)?.int64Value
        e.modified = attrs?[.modificationDate] as? Date
        e.method = format.displayName
        entries = [e]
    }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try StreamCodecs.decompress(format, from: url, to: tmp, progress: ArchiveProgress())
        let f = try RandomAccessFile(url: tmp)
        try streamRange(f, from: 0, length: f.size, progress: progress, sink: sink)
    }

    /// Nome del contenuto: dall'estensione (".tgz" → ".tar", "file.txt.gz" → "file.txt").
    static func innerName(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        let base = url.deletingPathExtension().lastPathComponent
        switch ext {
        case "tgz", "taz", "tbz", "tbz2", "tb2", "txz", "tlz", "tzst": return base + ".tar"
        case "cpgz": return base + ".cpio"
        case "svgz": return base + ".svg"
        default: return base.isEmpty ? url.lastPathComponent + ".out" : base
        }
    }
}
