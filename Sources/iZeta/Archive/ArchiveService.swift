import Foundation

/// Apertura, estrazione e creazione di archivi, indipendenti dal formato.
enum ArchiveService {

    // MARK: Apertura

    /// Apre un archivio. I flussi compressi che contengono un TAR (".tar.gz", ".tgz", …)
    /// vengono decompressi in una cartella temporanea e letti come TAR.
    static func open(_ url: URL, password: String? = nil, encoding: String.Encoding? = nil,
                     progress: ArchiveProgress = ArchiveProgress()) throws -> ArchiveReader {
        // archivi divisi: si uniscono le parti in un file temporaneo
        if let series = try Volumes.series(for: url) {
            let folder = Workspace.temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do {
                let joined = folder.appendingPathComponent(series.joinedName)
                let starts = try Volumes.join(series.parts, to: joined, progress: progress)
                let inner: ArchiveReader = series.isSplitZip
                    ? try ZipArchiveReader(url: joined, encoding: encoding, partStarts: starts)
                    : try open(joined, password: password, encoding: encoding, progress: progress)
                return WrappedReader(inner: inner, outer: inner.format, temp: folder, parts: series.parts.count)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }
        guard let format = ArchiveFormat.detect(url) ?? ArchiveFormat.fromExtension(url) else {
            if let reader = try openSelfExtracting(url, password: password, encoding: encoding) { return reader }
            // ultimo tentativo: libarchive riconosce anche varianti insolite dei formati comuni
            if let reader = try? NativeArchiveReader(url: url, format: .tar, encoding: encoding), !reader.entries.isEmpty { return reader }
            throw ArchiveError.unsupported(url.pathExtension.isEmpty ? "file senza estensione" : ".\(url.pathExtension)")
        }
        switch format {
        case .zip: return try ZipArchiveReader(url: url, encoding: encoding)
        case .rar: return try RarReader(url: Volumes.firstRarPart(url), password: password)
        case .sevenZip: return try SevenZipReader(url: url, password: password)
        case .tar: return try TarReader(url: url)
        case .xar: return try XARReader(url: url)
        case .cab, .lha, .rpm, .warc: return try NativeArchiveReader(url: url, format: format, encoding: encoding)
        case .iso: return try ISOReader(url: url)
        case .cpio: return try openCPIO(url)
        case .ar: return try ARReader(url: url)
        case .appleArchive: return try AppleArchiveReader(url: url)
        default:
            let tmp = Workspace.temp.appendingPathComponent(UUID().uuidString)
            do {
                try StreamCodecs.decompress(format, from: url, to: tmp, progress: progress)
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                throw error
            }
            if let inner = ArchiveFormat.sniff(tmp), inner == .tar || inner == .cpio {
                let reader: ArchiveReader = inner == .tar ? try TarReader(url: tmp) : try openCPIO(tmp)
                return WrappedReader(inner: reader, outer: format, temp: tmp)
            }
            try? FileManager.default.removeItem(at: tmp)
            return StreamReader(url: url, format: format, innerName: StreamReader.innerName(for: url))
        }
    }

    /// Il lettore interno copre le varianti testuali; quelle binarie storiche passano a libarchive.
    private static func openCPIO(_ url: URL) throws -> ArchiveReader {
        do { return try CPIOReader(url: url) } catch ArchiveError.unsupported(_) {
            return try NativeArchiveReader(url: url, format: .cpio)
        }
    }

    /// Programmi autoestraenti (.exe, .run…): lo ZIP si trova dalla coda, 7z e RAR dalla firma.
    private static func openSelfExtracting(_ url: URL, password: String?, encoding: String.Encoding?) throws -> ArchiveReader? {
        let file = try RandomAccessFile(url: url)
        guard file.size > 64 else { return nil }
        let head = [UInt8](try file.read(at: 0, count: 4))
        let isProgram = head.starts(with: [0x4D, 0x5A]) || head == [0x7F, 0x45, 0x4C, 0x46] || head.starts(with: [0x23, 0x21])
        guard isProgram else { return nil }
        if let zip = try? ZipArchiveReader(url: url, encoding: encoding), !zip.entries.isEmpty { return zip }
        let scan = try file.read(at: 0, count: Int(min(file.size, 8 << 20)))
        let signatures: [(ArchiveFormat, [UInt8])] = [
            (.sevenZip, [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00]), (.rar, [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]),
        ]
        for (format, signature) in signatures {
            var from = scan.startIndex
            while let r = scan.range(of: Data(signature), in: from..<scan.endIndex) {
                from = r.upperBound
                let offset = UInt64(r.lowerBound - scan.startIndex)
                let tmp = Workspace.temp.appendingPathComponent(UUID().uuidString)
                FileManager.default.createFile(atPath: tmp.path, contents: nil)
                let out = try FileHandle(forWritingTo: tmp)
                do {
                    try streamRange(file, from: offset, length: file.size - offset, progress: ArchiveProgress()) { try out.write(contentsOf: $0) }
                    try out.close()
                    let inner: ArchiveReader = format == .rar
                        ? try RarReader(url: tmp, password: password) : try SevenZipReader(url: tmp, password: password)
                    return WrappedReader(inner: inner, outer: format, temp: tmp)
                } catch let e as ArchiveError where e == .passwordRequired || e == .wrongPassword {
                    try? FileManager.default.removeItem(at: tmp)
                    throw e
                } catch {
                    // la firma può comparire anche nel codice del programma: si prova la successiva
                    try? FileManager.default.removeItem(at: tmp)
                }
            }
        }
        if let cab = try? NativeArchiveReader(url: url, format: .cab, encoding: encoding), !cab.entries.isEmpty { return cab }
        return nil
    }

    /// Pacchetti che sono ZIP ma si aprono come documenti (anteprima); restano esplorabili dal menu.
    static let documentPackages: Set<String> = ["docx", "xlsx", "pptx", "pages", "numbers", "key", "epub", "odt",
                                                 "ods", "odp", "usdz", "svgz", "3mf", "sketch", "kmz",
                                                 "docm", "xlsm", "pptm", "dotx", "xltx", "potx", "vsdx", "odg", "idml", "kra", "ora"]

    static func isArchive(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if documentPackages.contains(ext) || ext == "a" { return false }
        if Volumes.isPart(url) { return true }
        if ext.range(of: #"^(z|r)\d\d$"#, options: .regularExpression) != nil { return true }
        return ArchiveFormat.fromExtension(url) != nil
    }

    /// Apre un archivio provando le password indicate finché una funziona.
    /// Se nessuna va bene lancia `passwordRequired` (elenco cifrato) o restituisce `password` nil.
    static func open(_ url: URL, tryingPasswords candidates: [String], encoding: String.Encoding? = nil,
                     progress: ArchiveProgress = ArchiveProgress()) throws -> (reader: ArchiveReader, password: String?) {
        do {
            let reader = try open(url, password: nil, encoding: encoding, progress: progress)
            guard reader.needsPassword else { return (reader, nil) }
            return (reader, candidates.first { reader.checkPassword($0) })
        } catch let e as ArchiveError where e == .passwordRequired || e == .wrongPassword {
            for candidate in candidates {
                try progress.check()
                if let reader = try? open(url, password: candidate, encoding: encoding, progress: progress) { return (reader, candidate) }
            }
            throw ArchiveError.passwordRequired
        }
    }

    // MARK: Estrazione

    enum Overwrite: String, CaseIterable, Identifiable, Codable {
        case keepBoth, replace, skip
        var id: String { rawValue }
        var label: String {
            switch self {
            case .keepBoth: return "Mantieni entrambi"
            case .replace: return "Sostituisci"
            case .skip: return "Salta"
            }
        }
    }

    struct ExtractResult {
        var written: [URL] = []
        var skipped = 0
        var failures: [(String, String)] = []

        /// Riepilogo per l'utente: dice sempre perché un file non è stato scritto.
        var summary: String {
            var s = written.count == 1 ? "Estratto 1 file" : "Estratti \(written.count) file"
            if written.isEmpty && failures.isEmpty && skipped == 0 { s = "L'archivio non contiene file da estrarre" }
            if skipped > 0 { s += skipped == 1 ? " · 1 già presente saltato" : " · \(skipped) già presenti o non sicuri saltati" }
            if !failures.isEmpty { s += " · \(failures.count) non riusciti" }
            return s
        }
    }

    /// Estrae le voci indicate (e il contenuto delle cartelle selezionate) dentro `destination`.
    /// `stripPrefix` rimuove una cartella iniziale dai percorsi (estrazione da una sottocartella).
    static func extract(_ reader: ArchiveReader, entries selected: [ArchiveEntry]? = nil, to destination: URL,
                        password: String?, overwrite: Overwrite, stripPrefix: String = "",
                        continueOnError: Bool = true, progress: ArchiveProgress) throws -> ExtractResult {
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        var list: [ArchiveEntry]
        if let selected {
            let dirs = selected.filter(\.isDirectory).map { $0.path + "/" }
            let ids = Set(selected.map(\.id))
            list = reader.entries.filter { e in ids.contains(e.id) || dirs.contains { e.path.hasPrefix($0) } }
        } else {
            list = reader.entries
        }
        if reader.prefersArchiveOrder { list.sort { $0.id < $1.id } } else { list.sort { $0.path < $1.path } }
        let total = Double(max(1, list.reduce(Int64(0)) { $0 + max(0, $1.size) }))
        var done: Int64 = 0
        var result = ExtractResult()
        var dates: [(URL, Date)] = []

        // 7z: decompressione in un solo passaggio (blocchi solidi) prima della scrittura.
        let sevenZip = reader.base as? SevenZipReader
        defer { sevenZip?.discardPrepared() }
        if let sevenZip {
            let wanted = list.filter { e in
                guard !e.isDirectory, !e.isSymlink else { return false }
                if !stripPrefix.isEmpty && !e.path.hasPrefix(stripPrefix + "/") { return false }
                if overwrite == .skip {
                    let rel = stripPrefix.isEmpty ? e.path : String(e.path.dropFirst(stripPrefix.count + 1))
                    if fm.fileExists(atPath: destination.appendingPathComponent(rel).path) { return false }
                }
                return true
            }
            try sevenZip.prepare(wanted, password: password, progress: progress)
        }

        for e in list {
            try progress.check()
            var rel = e.path
            if !stripPrefix.isEmpty {
                guard rel.hasPrefix(stripPrefix + "/") else { continue }
                rel = String(rel.dropFirst(stripPrefix.count + 1))
            }
            guard !rel.isEmpty else { continue }
            // protezione "zip slip": percorso relativo senza risalite, verificato in modo lessicale
            // (indipendente da /var ↔ /private/var e dall'esistenza dei file)
            guard Self.isSafeRelative(rel) else { result.skipped += 1; continue }
            var target = destination.appendingPathComponent(rel)
            progress.update(Double(done) / total, e.name)
            if e.isDirectory {
                try? fm.createDirectory(at: target, withIntermediateDirectories: true)
                if let m = e.modified { dates.append((target, m)) }
                continue
            }
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) {
                switch overwrite {
                case .skip: result.skipped += 1; done += max(0, e.size); continue
                case .replace: try? fm.removeItem(at: target)
                case .keepBoth: target = FileOps.uniqueURL(target)
                }
            }
            if e.isSymlink {
                var link = e.linkTarget
                if link == nil, let z = reader.base as? ZipArchiveReader { link = z.linkTarget(e, password: password) }
                // solo collegamenti relativi che restano nella destinazione
                if let link, Self.linkStaysInside(link, from: (rel as NSString).deletingLastPathComponent) {
                    try? fm.createSymbolicLink(atPath: target.path, withDestinationPath: link)
                }
                continue
            }
            do {
                fm.createFile(atPath: target.path, contents: nil)
                let h = try FileHandle(forWritingTo: target)
                do {
                    try reader.read(e, password: password, progress: progress) { chunk in
                        try h.write(contentsOf: chunk)
                        done += Int64(chunk.count)
                        progress.update(Double(done) / total)
                    }
                    try h.close()
                } catch {
                    try? h.close()
                    try? fm.removeItem(at: target)
                    throw error
                }
                var attrs: [FileAttributeKey: Any] = [:]
                if let m = e.modified { attrs[.modificationDate] = m }
                if let p = e.permissions, p & 0o400 != 0 { attrs[.posixPermissions] = NSNumber(value: p | 0o600) }
                if !attrs.isEmpty { try? fm.setAttributes(attrs, ofItemAtPath: target.path) }
                result.written.append(target)
            } catch let err as ArchiveError where err == .cancelled || err == .passwordRequired || err == .wrongPassword {
                throw err
            } catch {
                if !continueOnError { throw error }
                result.failures.append((e.path, error.localizedDescription))
            }
        }
        for (u, d) in dates.reversed() { try? fm.setAttributes([.modificationDate: d], ofItemAtPath: u.path) }
        progress.update(1)
        return result
    }

    /// Percorso relativo sicuro: niente "/" iniziale né componenti "..".
    static func isSafeRelative(_ rel: String) -> Bool {
        !rel.hasPrefix("/") && !rel.split(separator: "/").contains("..")
    }

    /// Vero se un collegamento simbolico relativo, creato nella cartella `dir` (relativa alla
    /// destinazione), punta ancora dentro la destinazione.
    static func linkStaysInside(_ link: String, from dir: String) -> Bool {
        guard !link.isEmpty, !link.hasPrefix("/") else { return false }
        var stack = dir.split(separator: "/").map(String.init)
        for c in link.split(separator: "/").map(String.init) {
            if c == "." || c.isEmpty { continue }
            if c == ".." {
                if stack.isEmpty { return false }
                stack.removeLast()
            } else {
                stack.append(c)
            }
        }
        return true
    }

    /// Verifica l'integrità decomprimendo tutto senza scrivere su disco.
    static func test(_ reader: ArchiveReader, password: String?, progress: ArchiveProgress) throws -> [(String, String)] {
        if let sevenZip = reader.base as? SevenZipReader,
           let problems = try sevenZip.integrityTest(password: password, progress: progress) {
            return problems
        }
        let files = reader.entries.filter { !$0.isDirectory && !$0.isSymlink }
        let total = Double(max(1, files.reduce(Int64(0)) { $0 + max(0, $1.size) }))
        var done: Int64 = 0
        var problems: [(String, String)] = []
        for e in files {
            try progress.check()
            progress.update(Double(done) / total, e.name)
            do {
                try reader.read(e, password: password, progress: progress) { chunk in
                    done += Int64(chunk.count)
                }
            } catch let err as ArchiveError where err == .cancelled || err == .passwordRequired {
                throw err
            } catch {
                problems.append((e.path, error.localizedDescription))
            }
        }
        progress.update(1)
        return problems
    }
}

/// TAR/CPIO dentro un flusso compresso, o archivio diviso in parti: tiene in vita il file temporaneo.
final class WrappedReader: ArchiveReader {
    let inner: ArchiveReader
    let outer: ArchiveFormat
    private let temp: URL
    var format: ArchiveFormat { outer }
    var entries: [ArchiveEntry] { inner.entries }
    var innerFormat: ArchiveFormat { inner.format }
    var base: ArchiveReader { inner.base }
    var comment: String? { inner.comment }
    var needsPassword: Bool { inner.needsPassword }
    var prefersArchiveOrder: Bool { inner.prefersArchiveOrder }
    /// Numero di parti di un archivio diviso (1 se non è diviso).
    let parts: Int

    func checkPassword(_ password: String) -> Bool { inner.checkPassword(password) }

    init(inner: ArchiveReader, outer: ArchiveFormat, temp: URL, parts: Int = 1) {
        self.parts = parts
        self.inner = inner
        self.outer = outer
        self.temp = temp
    }

    deinit { try? FileManager.default.removeItem(at: temp) }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        try inner.read(entry, password: password, progress: progress, sink: sink)
    }
}
