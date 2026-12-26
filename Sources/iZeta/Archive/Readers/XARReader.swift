import Foundation

/// XAR: pacchetti di installazione macOS (.pkg), .xip e .xar. L'indice è un XML compresso.
final class XARReader: ArchiveReader {
    let format: ArchiveFormat = .xar
    private(set) var entries: [ArchiveEntry] = []
    private let file: RandomAccessFile
    private let heapStart: UInt64
    private var nodes: [Int: Node] = [:]

    fileprivate struct Node {
        var name = ""
        var type = "file"
        var link: String?
        var mode: UInt16?
        var modified: Date?
        var offset: UInt64 = 0
        var length: UInt64 = 0
        var size: Int64 = 0
        var encoding = ""
        var hasData = false
    }

    init(url: URL) throws {
        file = try RandomAccessFile(url: url)
        guard file.size >= 28 else { throw ArchiveError.corrupted("intestazione XAR") }
        let head = [UInt8](try file.read(at: 0, count: 28))
        func big(_ at: Int, _ count: Int) -> UInt64 { head[at..<(at + count)].reduce(0) { $0 << 8 | UInt64($1) } }
        guard big(0, 4) == 0x7861_7221 else { throw ArchiveError.corrupted("firma XAR mancante") }
        let headerSize = big(4, 2)
        let compressed = big(8, 8)
        guard headerSize >= 28, compressed > 6, compressed <= 256 << 20, headerSize + compressed <= file.size else {
            throw ArchiveError.corrupted("indice XAR non valido")
        }
        heapStart = headerSize + compressed
        let packed = try file.read(at: headerSize, count: Int(compressed))
        // zlib: due byte di intestazione, poi DEFLATE grezzo
        let xml = try DeflateStream(.decompress).process(Data(packed.dropFirst(2)), final: true)
        let toc = TableOfContents()
        let parser = XMLParser(data: xml)
        parser.delegate = toc
        guard parser.parse() else { throw ArchiveError.corrupted("indice XAR illeggibile") }
        for (index, item) in toc.files.enumerated() {
            let node = item.node
            let p = ArchiveEntry.normalize(toc.path(of: index))
            guard !p.isEmpty else { continue }
            let id = entries.count
            var e = ArchiveEntry(id: id, path: p, isDirectory: node.type == "directory",
                                 size: node.type == "directory" ? 0 : node.size)
            e.modified = node.modified
            e.permissions = node.mode
            if node.type == "symlink" {
                e.isSymlink = true
                e.linkTarget = node.link
            } else if node.hasData {
                e.compressedSize = Int64(node.length)
                e.method = Self.methodName(node.encoding)
            }
            nodes[id] = node
            entries.append(e)
        }
    }

    private static func methodName(_ encoding: String) -> String {
        if encoding.hasSuffix("gzip") { return "Deflate" }
        if encoding.hasSuffix("bzip2") { return "BZip2" }
        if encoding.hasSuffix("lzma") { return "LZMA" }
        if encoding.hasSuffix("xz") { return "XZ" }
        return "Store"
    }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        guard let n = nodes[entry.id], n.hasData, n.length > 0 else { return }
        let start = heapStart + n.offset
        guard start <= file.size, n.length <= file.size - start else { throw ArchiveError.corrupted("dati di «\(entry.name)» fuori dal file") }
        switch Self.methodName(n.encoding) {
        case "Deflate":
            guard n.length > 2 else { return }
            let codec = try DeflateStream(.decompress)
            var left = n.length - 2
            try streamRange(file, from: start + 2, length: left, progress: progress) { d in
                left -= UInt64(d.count)
                let out = try codec.process(d, final: left == 0)
                if !out.isEmpty { try sink(out) }
            }
            if !codec.finished { throw ArchiveError.corrupted("dati di «\(entry.name)» incompleti") }
        case "BZip2", "LZMA", "XZ":
            let codec = try NativeCodec(Self.methodName(n.encoding) == "BZip2" ? .bzip2Decode : .lzmaDecode)
            var left = n.length
            try streamRange(file, from: start, length: left, progress: progress) { d in
                left -= UInt64(d.count)
                try codec.process(d, final: left == 0, sink: sink)
            }
        default:
            try streamRange(file, from: start, length: n.length, progress: progress, sink: sink)
        }
    }

    /// Lettura dell'indice: elementi `file` annidati con `data` (offset, length, size, encoding).
    private final class TableOfContents: NSObject, XMLParserDelegate {
        var files: [(parent: Int?, node: Node)] = []
        private var stack: [String] = []
        private var nesting: [Int] = []
        private var text = ""
        private var base64Name = false

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            let parent = stack.last
            stack.append(element)
            text = ""
            if element == "file" {
                files.append((parent: nesting.last, node: Node()))
                nesting.append(files.count - 1)
            } else if element == "name" {
                base64Name = attributes["enctype"] == "base64"
            } else if element == "data", parent == "file", let i = nesting.last {
                files[i].node.hasData = true
            } else if element == "encoding", parent == "data", let i = nesting.last {
                files[i].node.encoding = attributes["style"] ?? ""
            }
        }

        /// Percorso completo risalendo le cartelle (gli indici dei genitori precedono sempre i figli).
        func path(of index: Int) -> String {
            var parts = [files[index].node.name]
            var parent = files[index].parent
            while let p = parent {
                parts.append(files[p].node.name)
                parent = files[p].parent
            }
            return parts.reversed().joined(separator: "/")
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            stack.removeLast()
            let parent = stack.last
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = ""
            guard let i = nesting.last else { return }
            if element == "file" {
                nesting.removeLast()
                return
            }
            if parent == "file" {
                switch element {
                case "name":
                    var name = value
                    if base64Name, let d = Data(base64Encoded: value) { name = String(decoding: d, as: UTF8.self) }
                    files[i].node.name = name
                case "type": files[i].node.type = value
                case "link": files[i].node.link = value
                case "mode": files[i].node.mode = UInt16(value, radix: 8).map { $0 & 0o7777 }
                case "mtime": files[i].node.modified = ISO8601DateFormatter().date(from: value)
                default: break
                }
            } else if parent == "data", stack.count >= 2, stack[stack.count - 2] == "file" {
                switch element {
                case "offset": files[i].node.offset = UInt64(value) ?? 0
                case "length": files[i].node.length = UInt64(value) ?? 0
                case "size": files[i].node.size = Int64(value) ?? 0
                default: break
                }
            }
        }
    }
}
