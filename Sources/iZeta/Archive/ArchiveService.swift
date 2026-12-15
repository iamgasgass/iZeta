import Foundation

/// Apertura, estrazione e creazione di archivi, indipendenti dal formato.
enum ArchiveService {

    // MARK: Apertura

    /// Apre un archivio. I flussi compressi che contengono un TAR (".tar.gz", ".tgz", …)
    /// vengono decompressi in una cartella temporanea e letti come TAR.
    static func open(_ url: URL, password: String? = nil, encoding: String.Encoding? = nil,
                     progress: ArchiveProgress = ArchiveProgress()) throws -> ArchiveReader {
        guard let format = ArchiveFormat.detect(url) ?? ArchiveFormat.fromExtension(url) else {
            throw ArchiveError.unsupported(url.pathExtension.isEmpty ? "file senza estensione" : ".\(url.pathExtension)")
        }
        switch format {
        case .zip: return try ZipArchiveReader(url: url, encoding: encoding)
        case .rar: return try RarReader(url: url, password: password)
        case .sevenZip: return try SevenZipReader(url: url, password: password)
        case .tar: return try TarReader(url: url)
        case .iso: return try ISOReader(url: url)
        case .cpio: return try CPIOReader(url: url)
        case .ar: return try ARReader(url: url)
        case .appleArchive: return try AppleArchiveReader(url: url)
        default:
            let tmp = Workspace.temp.appendingPathComponent(UUID().uuidString)
            try StreamCodecs.decompress(format, from: url, to: tmp, progress: progress)
            if let inner = ArchiveFormat.sniff(tmp), inner == .tar || inner == .cpio {
                let reader: ArchiveReader = inner == .tar ? try TarReader(url: tmp) : try CPIOReader(url: tmp)
                return WrappedReader(inner: reader, outer: format, temp: tmp)
            }
            try? FileManager.default.removeItem(at: tmp)
            return StreamReader(url: url, format: format, innerName: StreamReader.innerName(for: url))
        }
    }

    /// Pacchetti che sono ZIP ma si aprono come documenti (anteprima); restano esplorabili dal menu.
    static let documentPackages: Set<String> = ["docx", "xlsx", "pptx", "pages", "numbers", "key", "epub", "odt",
                                                 "ods", "odp", "usdz", "svgz", "3mf", "sketch", "kmz"]

    static func isArchive(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if documentPackages.contains(ext) || ext == "a" { return false }
        return ArchiveFormat.fromExtension(url) != nil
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
        list.sort { $0.path < $1.path }
        let total = Double(max(1, list.reduce(Int64(0)) { $0 + max(0, $1.size) }))
        var done: Int64 = 0
        var result = ExtractResult()
        var dates: [(URL, Date)] = []

        // 7z: decompressione in un solo passaggio (blocchi solidi) prima della scrittura.
        let sevenZip = reader as? SevenZipReader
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
                if link == nil, let z = reader as? ZipArchiveReader { link = z.linkTarget(e, password: password) }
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
        if let sevenZip = reader as? SevenZipReader,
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

/// TAR/CPIO dentro un flusso compresso: tiene in vita il file temporaneo decompresso.
final class WrappedReader: ArchiveReader {
    let inner: ArchiveReader
    let outer: ArchiveFormat
    private let temp: URL
    var format: ArchiveFormat { outer }
    var entries: [ArchiveEntry] { inner.entries }
    var innerFormat: ArchiveFormat { inner.format }

    init(inner: ArchiveReader, outer: ArchiveFormat, temp: URL) {
        self.inner = inner
        self.outer = outer
        self.temp = temp
    }

    deinit { try? FileManager.default.removeItem(at: temp) }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        try inner.read(entry, password: password, progress: progress, sink: sink)
    }
}
