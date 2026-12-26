import Foundation
import IZCodecs

/// CAB, LHA/LZH, RPM, WARC e altri contenitori letti con libarchive.
/// La libreria legge in sequenza: per una voce precedente si riapre l'archivio dall'inizio,
/// perciò l'estrazione completa segue l'ordine dell'archivio (`prefersArchiveOrder`).
final class NativeArchiveReader: ArchiveReader {
    let format: ArchiveFormat
    private(set) var entries: [ArchiveEntry] = []
    /// Avviso quando l'elenco si interrompe per un errore: le voci già lette restano disponibili.
    private(set) var comment: String?
    let prefersArchiveOrder = true

    private let url: URL
    private let lock = NSLock()
    private var handle: OpaquePointer?
    /// Indice dell'ultima intestazione letta dal flusso aperto.
    private var position = -1
    /// Collegamenti fisici: indice della voce che contiene davvero i dati.
    private var sameDataAs: [Int: Int] = [:]

    init(url: URL, format: ArchiveFormat, encoding: String.Encoding? = nil) throws {
        self.url = url
        self.format = format
        let h = try Self.open(url)
        defer { iz_archive_close(h) }
        var list: [ArchiveEntry] = []
        var byPath: [String: Int] = [:]
        var index = 0
        var raw = iz_entry()
        while true {
            let r = iz_archive_next(h, &raw)
            if r == 0 { break }
            if r < 0 {
                let reason = Self.message(h)
                if list.isEmpty { throw ArchiveError.corrupted(reason) }
                comment = "Attenzione: archivio incompleto o danneggiato, l'elenco potrebbe non contenere tutti i file (\(reason))."
                break
            }
            defer { index += 1 }
            guard Int32(raw.type) != IZ_TYPE_OTHER, let bytes = raw.path else { continue }
            let nameData = Data(bytes: bytes, count: raw.path_length)
            let name = Self.decode(nameData, isUTF8: raw.path_is_utf8 != 0, format: format, encoding: encoding)
            let path = ArchiveEntry.normalize(name)
            guard !path.isEmpty else { continue }
            let isDirectory = raw.type == IZ_TYPE_DIRECTORY || name.hasSuffix("/")
            var e = ArchiveEntry(id: index, path: path, isDirectory: isDirectory,
                                 size: raw.has_size != 0 ? raw.size : (isDirectory ? 0 : -1))
            if raw.has_mtime != 0 { e.modified = Date(timeIntervalSince1970: TimeInterval(raw.mtime)) }
            if raw.mode != 0 { e.permissions = UInt16(truncatingIfNeeded: raw.mode & 0o7777) }
            e.isEncrypted = raw.encrypted != 0
            let link = raw.link.map { String(cString: $0) }
            if raw.type == IZ_TYPE_SYMLINK {
                e.isSymlink = true
                e.linkTarget = link
                e.size = 0
            } else if raw.type == IZ_TYPE_HARDLINK {
                guard let link, let target = byPath[ArchiveEntry.normalize(link)] else { continue }
                let original = sameDataAs[target] ?? target
                sameDataAs[index] = original
                e.size = list.first { $0.id == original }?.size ?? -1
            }
            byPath[path] = index
            list.append(e)
        }
        if list.isEmpty, comment == nil, format != .warc, format != .cpio {
            // un file qualsiasi può sembrare un contenitore vuoto
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            if size > 1024 { throw ArchiveError.corrupted("nessuna voce trovata") }
        }
        entries = list
    }

    deinit { if let handle { iz_archive_close(handle) } }

    private static func open(_ url: URL) throws -> OpaquePointer {
        var error = [CChar](repeating: 0, count: 256)
        guard let h = iz_archive_open(url.path, &error, error.count) else {
            let reason = String(cString: error)
            throw ArchiveError.corrupted(reason.isEmpty ? "formato non riconosciuto" : reason)
        }
        return h
    }

    private static func message(_ h: OpaquePointer) -> String {
        guard let m = iz_archive_error(h) else { return "errore di lettura" }
        let s = String(cString: m)
        return s.isEmpty ? "errore di lettura" : s
    }

    /// Nomi senza Unicode: la codifica scelta dall'utente, poi quelle tipiche del formato.
    private static func decode(_ d: Data, isUTF8: Bool, format: ArchiveFormat, encoding: String.Encoding?) -> String {
        if let encoding, !d.allSatisfy({ $0 < 0x80 }), let s = String(data: d, encoding: encoding) { return s }
        if isUTF8 || encoding == nil, let s = String(data: d, encoding: .utf8) { return s }
        var tries: [String.Encoding] = [.windowsCP1252, ZipReader.cp437]
        if format == .lha { tries.insert(.shiftJIS, at: 0) }
        for t in tries { if let s = String(data: d, encoding: t) { return s } }
        return String(decoding: d, as: UTF8.self)
    }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        guard !entry.isDirectory, !entry.isSymlink else { return }
        if entry.isEncrypted { throw ArchiveError.unsupported("voce cifrata in un archivio \(format.displayName)") }
        let target = sameDataAs[entry.id] ?? entry.id
        lock.lock()
        defer { lock.unlock() }
        if handle == nil || position >= target {
            if let handle { iz_archive_close(handle) }
            handle = nil
            position = -1
            handle = try Self.open(url)
        }
        guard let h = handle else { return }
        var raw = iz_entry()
        while position < target {
            try progress.check()
            guard iz_archive_next(h, &raw) > 0 else { throw ArchiveError.corrupted(Self.message(h)) }
            position += 1
        }
        let size = 256 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        while true {
            try progress.check()
            let n = iz_archive_read(h, buffer, size)
            if n == 0 { break }
            if n < 0 { throw ArchiveError.corrupted(Self.message(h)) }
            try sink(Data(bytes: buffer, count: n))
        }
    }
}
