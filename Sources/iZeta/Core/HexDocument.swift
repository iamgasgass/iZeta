import Foundation

/// Modifica esadecimale di file di qualsiasi dimensione: in memoria restano solo i byte cambiati.
final class HexDocument {
    let url: URL
    private(set) var size: UInt64
    private var file: RandomAccessFile
    private(set) var changes: [UInt64: UInt8] = [:]
    private var undoStack: [(UInt64, UInt8?)] = []

    init(url: URL) throws {
        self.url = url
        file = try RandomAccessFile(url: url)
        size = file.size
    }

    var isModified: Bool { !changes.isEmpty }
    var canUndo: Bool { !undoStack.isEmpty }

    func bytes(at offset: UInt64, count: Int) throws -> [UInt8] {
        guard offset < size else { return [] }
        let n = Int(min(UInt64(count), size - offset))
        var out = [UInt8](try file.read(at: offset, count: n))
        if !changes.isEmpty {
            for i in 0..<n { if let c = changes[offset + UInt64(i)] { out[i] = c } }
        }
        return out
    }

    func isChanged(_ offset: UInt64) -> Bool { changes[offset] != nil }

    /// Sovrascrive byte a partire da `offset` (la lunghezza del file non cambia).
    func write(_ new: [UInt8], at offset: UInt64) throws {
        guard offset + UInt64(new.count) <= size else { throw ArchiveError.io("I byte superano la fine del file.") }
        let original = [UInt8](try file.read(at: offset, count: new.count))
        for (i, b) in new.enumerated() {
            let at = offset + UInt64(i)
            undoStack.append((at, changes[at]))
            changes[at] = b == original[i] ? nil : b
        }
    }

    func undo() {
        guard let (at, old) = undoStack.popLast() else { return }
        changes[at] = old
    }

    func save() throws {
        guard isModified else { return }
        let h = try FileHandle(forUpdating: url)
        defer { try? h.close() }
        // byte vicini scritti insieme
        var run: [UInt8] = []
        var start: UInt64 = 0
        func flush() throws {
            guard !run.isEmpty else { return }
            try h.seek(toOffset: start)
            try h.write(contentsOf: Data(run))
            run = []
        }
        for (at, b) in changes.sorted(by: { $0.key < $1.key }) {
            if run.isEmpty || at != start + UInt64(run.count) { try flush(); start = at }
            run.append(b)
        }
        try flush()
        try h.synchronize()
        changes = [:]
        undoStack = []
        file = try RandomAccessFile(url: url)
        size = file.size
    }

    /// Cerca una sequenza di byte da `from`, tornando all'inizio del file. Con `foldCase` ignora maiuscole e minuscole ASCII.
    func find(_ pattern: [UInt8], from: UInt64 = 0, foldCase: Bool = false, isCancelled: () -> Bool = { false }) throws -> UInt64? {
        guard !pattern.isEmpty, UInt64(pattern.count) <= size else { return nil }
        func fold(_ b: UInt8) -> UInt8 { foldCase && (0x41...0x5A).contains(b) ? b | 0x20 : b }
        let needle = pattern.map(fold)
        func scan(_ range: Range<UInt64>) throws -> UInt64? {
            var at = range.lowerBound
            let chunk = 1 << 20
            while at < range.upperBound, !isCancelled() {
                let b = try bytes(at: at, count: chunk + needle.count - 1)
                if b.count >= needle.count {
                    let last = min(b.count - needle.count, Int(min(range.upperBound - at, UInt64(chunk))) - 1)
                    var i = 0
                    while i <= last {
                        if fold(b[i]) == needle[0] {
                            var k = 1
                            while k < needle.count, fold(b[i + k]) == needle[k] { k += 1 }
                            if k == needle.count { return at + UInt64(i) }
                        }
                        i += 1
                    }
                }
                at += UInt64(chunk)
            }
            return nil
        }
        let start = min(from, size)
        if let r = try scan(start..<size) { return r }
        return start > 0 ? try scan(0..<start) : nil
    }

    /// "DE AD be ef" o "0xDEADBEEF" → byte. Nil se non è esadecimale valido.
    static func parseHex(_ s: String) -> [UInt8]? {
        let clean = s.replacingOccurrences(of: "0x", with: "", options: .caseInsensitive).filter { !$0.isWhitespace && $0 != "," }
        guard !clean.isEmpty, clean.count % 2 == 0, clean.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        let c = Array(clean)
        return stride(from: 0, to: c.count, by: 2).compactMap { UInt8(String(c[$0...($0 + 1)]), radix: 16) }
    }

    /// Sequenze di testo leggibile, come il comando `strings`.
    static func strings(in url: URL, minimum: Int = 5, limit: Int = 20_000, isCancelled: () -> Bool = { false }) throws -> [(offset: UInt64, text: String)] {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var out: [(offset: UInt64, text: String)] = []
        var run: [UInt8] = []
        var pos: UInt64 = 0
        func close() {
            if run.count >= minimum { out.append((pos - UInt64(run.count), String(decoding: run, as: UTF8.self))) }
            run.removeAll(keepingCapacity: true)
        }
        while !isCancelled(), out.count < limit, let d = try h.read(upToCount: 1 << 18), !d.isEmpty {
            for b in d {
                if (0x20...0x7E).contains(b) || b == 0x09 {
                    run.append(b)
                    if run.count >= 4096 { pos += 1; close(); continue }
                } else { close() }
                pos += 1
            }
        }
        close()
        return out
    }
}
