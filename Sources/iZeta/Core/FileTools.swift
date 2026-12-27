import Foundation

// MARK: Permessi

/// Permessi POSIX di un file (rwx per proprietario, gruppo e altri, più setuid, setgid e sticky).
struct FilePermissions: Equatable {
    var mode: UInt16

    init(mode: UInt16) { self.mode = mode & 0o7777 }

    init?(octal: String) {
        guard (3...4).contains(octal.count), let v = UInt16(octal, radix: 8) else { return nil }
        self.init(mode: v)
    }

    static func of(_ url: URL) -> FilePermissions? {
        let a = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (a?[.posixPermissions] as? NSNumber).map { FilePermissions(mode: UInt16(truncatingIfNeeded: $0.intValue)) }
    }

    var octal: String {
        let s = String(mode, radix: 8)
        return String(repeating: "0", count: max(0, 3 - s.count)) + s
    }

    /// Come in `ls -l`: "rwxr-xr-x".
    var symbolic: String {
        var out = ""
        let groups: [(shift: UInt16, special: UInt16, on: String, off: String)] = [
            (6, 0o4000, "s", "S"), (3, 0o2000, "s", "S"), (0, 0o1000, "t", "T"),
        ]
        for (shift, special, on, off) in groups {
            let bits = (mode >> shift) & 7
            out += bits & 4 != 0 ? "r" : "-"
            out += bits & 2 != 0 ? "w" : "-"
            if mode & special != 0 { out += bits & 1 != 0 ? on : off } else { out += bits & 1 != 0 ? "x" : "-" }
        }
        return out
    }

    func has(_ bit: UInt16) -> Bool { mode & bit != 0 }
    mutating func set(_ bit: UInt16, _ on: Bool) { if on { mode |= bit } else { mode &= ~bit } }

    /// Applica i permessi, anche a tutto il contenuto di una cartella. Restituisce quanti elementi sono cambiati.
    /// Con `keepFoldersOpen` le cartelle conservano il permesso di accesso dove c'è quello di lettura.
    @discardableResult
    static func apply(_ p: FilePermissions, to url: URL, recursive: Bool, keepFoldersOpen: Bool = true) throws -> Int {
        let fm = FileManager.default
        var list = [url]
        if recursive, let en = fm.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
            while let u = en.nextObject() as? URL { list.append(u) }
        }
        var n = 0
        // dal basso verso l'alto: una cartella resa illeggibile non blocca il proprio contenuto
        for u in list.reversed() {
            let v = try u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if v.isSymbolicLink == true { continue }
            var mode = p.mode
            if recursive && keepFoldersOpen && v.isDirectory == true { mode |= (mode & 0o444) >> 2 }
            try fm.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: u.path)
            n += 1
        }
        return n
    }
}

// MARK: Collegamenti simbolici

enum Symlinks {
    static func target(of url: URL) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) }

    /// Percorso di `target` relativo alla cartella `dir`. I collegamenti relativi restano validi anche
    /// quando iOS cambia la posizione della cartella dell'app (succede a ogni aggiornamento).
    static func relativePath(from dir: URL, to target: URL) -> String {
        let a = CanonicalPath.of(dir).split(separator: "/").map(String.init)
        // la destinazione può essere a sua volta un collegamento: si risolve solo la cartella che la contiene
        let b = (CanonicalPath.of(target.deletingLastPathComponent()) + "/" + target.lastPathComponent).split(separator: "/").map(String.init)
        var i = 0
        while i < a.count, i < b.count - 1, a[i] == b[i] { i += 1 }
        return (Array(repeating: "..", count: a.count - i) + b[i...]).joined(separator: "/")
    }

    @discardableResult
    static func create(to target: URL, in dir: URL, name: String? = nil) throws -> URL {
        let link = FileOps.uniqueURL(dir.appendingPathComponent(name ?? target.lastPathComponent))
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: relativePath(from: dir, to: target))
        return link
    }
}

// MARK: Rinomina multipla

struct BatchRename {
    enum Case: String, CaseIterable, Identifiable {
        case keep, lower, upper, capitalized
        var id: String { rawValue }
        var label: String {
            switch self {
            case .keep: return "Non cambiare"
            case .lower: return "minuscole"
            case .upper: return "MAIUSCOLE"
            case .capitalized: return "Iniziali Maiuscole"
            }
        }
    }

    var find = ""
    var replacement = ""
    var isRegex = false
    var matchCase = false
    var prefix = ""
    var suffix = ""
    var letterCase = Case.keep
    /// Se non è vuoto sostituisce tutto il nome (la numerazione distingue gli elementi).
    var newName = ""
    var numbering = false
    var firstNumber = 1
    var digits = 2
    /// Nuova estensione; vuota = invariata.
    var newExtension = ""

    /// Nome risultante per l'elemento in posizione `index`. L'estensione non viene toccata dalle regole sul nome.
    func apply(to name: String, index: Int, isDirectory: Bool = false) throws -> String {
        let ns = name as NSString
        let hasExt = !isDirectory && !ns.pathExtension.isEmpty && !ns.deletingPathExtension.isEmpty
        var base = hasExt ? ns.deletingPathExtension : name
        var ext = hasExt ? ns.pathExtension : ""
        if !newName.isEmpty { base = newName }
        if !find.isEmpty {
            if isRegex {
                let re: NSRegularExpression
                do { re = try NSRegularExpression(pattern: find, options: matchCase ? [] : [.caseInsensitive]) }
                catch { throw ArchiveError.io("Espressione regolare non valida.") }
                base = re.stringByReplacingMatches(in: base, range: NSRange(base.startIndex..., in: base), withTemplate: replacement)
            } else {
                base = base.replacingOccurrences(of: find, with: replacement, options: matchCase ? [] : [.caseInsensitive])
            }
        }
        switch letterCase {
        case .keep: break
        case .lower: base = base.lowercased()
        case .upper: base = base.uppercased()
        case .capitalized: base = base.capitalized
        }
        base = prefix + base + suffix
        if numbering {
            let n = String(firstNumber + index)
            base += (base.isEmpty ? "" : " ") + String(repeating: "0", count: max(0, digits - n.count)) + n
        }
        if !newExtension.isEmpty && !isDirectory { ext = newExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
        let out = (ext.isEmpty ? base : base + "." + ext).trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !out.isEmpty, out != ".", out != "..", out.utf8.count <= 255 else { throw ArchiveError.io("Nome non valido per «\(name)».") }
        return out
    }

    /// Nomi nuovi per tutti gli elementi; segnala i conflitti prima di toccare i file.
    func plan(_ urls: [URL]) throws -> [(from: URL, to: URL)] {
        let fm = FileManager.default
        var out: [(from: URL, to: URL)] = []
        var used = Set<String>()
        let sources = Set(urls.map { $0.path.lowercased() })
        for (i, u) in urls.enumerated() {
            var isDir: ObjCBool = false
            fm.fileExists(atPath: u.path, isDirectory: &isDir)
            let name = try apply(to: u.lastPathComponent, index: i, isDirectory: isDir.boolValue)
            let dst = u.deletingLastPathComponent().appendingPathComponent(name)
            let key = dst.path.lowercased()
            guard used.insert(key).inserted else { throw ArchiveError.io("Due elementi avrebbero lo stesso nome: «\(name)». Aggiungi la numerazione.") }
            if fm.fileExists(atPath: dst.path) && !sources.contains(key) { throw ArchiveError.io("Esiste già «\(name)».") }
            out.append((u, dst))
        }
        return out
    }

    /// Rinomina in due passaggi, così anche gli scambi (a→b, b→a) riescono. Se qualcosa va storto ripristina i nomi.
    static func perform(_ plan: [(from: URL, to: URL)]) throws {
        let fm = FileManager.default
        let changes = plan.filter { $0.from.lastPathComponent != $0.to.lastPathComponent }
        var staged: [(temp: URL, from: URL, to: URL)] = []
        var finished = 0
        do {
            for c in changes {
                let t = c.from.deletingLastPathComponent().appendingPathComponent(".izeta-\(UUID().uuidString)")
                try fm.moveItem(at: c.from, to: t)
                staged.append((t, c.from, c.to))
            }
            for s in staged {
                try fm.moveItem(at: s.temp, to: s.to)
                finished += 1
            }
        } catch {
            for s in staged[..<finished] { try? fm.moveItem(at: s.to, to: s.temp) }
            for s in staged { try? fm.moveItem(at: s.temp, to: s.from) }
            throw error
        }
    }
}

// MARK: Ricerca

struct FileSearch {
    var name = ""
    /// Testo da cercare dentro i file.
    var content = ""
    var matchCase = false
    var useRegex = false
    var minSize: Int64?
    var maxSize: Int64?
    var modifiedAfter: Date?
    var modifiedBefore: Date?
    /// Estensioni ammesse (minuscole); vuoto = tutte.
    var extensions: Set<String> = []
    var includeHidden = false
    var foldersOnly = false
    var filesOnly = false

    var isEmpty: Bool {
        name.isEmpty && content.isEmpty && minSize == nil && maxSize == nil && modifiedAfter == nil && modifiedBefore == nil && extensions.isEmpty
            && !foldersOnly && !filesOnly
    }

    struct Match { let url: URL; let line: String? }

    /// Cerca in `root` e nelle sottocartelle. `accept` aggiunge un filtro proprio dell'app (per esempio il tipo di file).
    func run(in root: URL, limit: Int = 1000, accept: (URL) -> Bool = { _ in true }, isCancelled: () -> Bool = { false },
             found: (Match) -> Void) throws {
        var options: NSRegularExpression.Options = []
        if !matchCase { options.insert(.caseInsensitive) }
        func expression(_ s: String) throws -> NSRegularExpression? {
            guard !s.isEmpty else { return nil }
            do { return try NSRegularExpression(pattern: useRegex ? s : NSRegularExpression.escapedPattern(for: s), options: options) }
            catch { throw ArchiveError.io("Espressione regolare non valida.") }
        }
        let nameRE = try expression(name)
        let textRE = try expression(content)
        let filtersFiles = minSize != nil || maxSize != nil || !extensions.isEmpty || textRE != nil || filesOnly
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                      options: includeHidden ? [] : [.skipsHiddenFiles]) else { return }
        var n = 0
        while let u = en.nextObject() as? URL {
            if isCancelled() || n >= limit { return }
            let v = try? u.resourceValues(forKeys: Set(keys))
            let isDir = v?.isDirectory == true
            if isDir && filtersFiles || !isDir && foldersOnly { continue }
            let file = u.lastPathComponent
            if let nameRE, nameRE.firstMatch(in: file, range: NSRange(file.startIndex..., in: file)) == nil { continue }
            if !extensions.isEmpty && !extensions.contains(u.pathExtension.lowercased()) { continue }
            let size = Int64(v?.fileSize ?? 0)
            if let minSize, size < minSize { continue }
            if let maxSize, size > maxSize { continue }
            let date = v?.contentModificationDate ?? .distantPast
            if let modifiedAfter, date < modifiedAfter { continue }
            if let modifiedBefore, date > modifiedBefore { continue }
            guard accept(u) else { continue }
            var line: String?
            if let textRE {
                line = Self.firstLine(matching: textRE, in: u, isCancelled: isCancelled)
                if line == nil { continue }
            }
            n += 1
            found(Match(url: u, line: line))
        }
    }

    /// Prima riga di testo che contiene la corrispondenza. I file binari vengono saltati, quelli enormi letti a blocchi.
    private static func firstLine(matching re: NSRegularExpression, in url: URL, isCancelled: () -> Bool) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var carry = Data()
        var first = true
        while !isCancelled(), let d = try? h.read(upToCount: 1 << 20), !d.isEmpty {
            var block = carry + d
            if first {
                first = false
                let utf16 = d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF])
                if utf16 {
                    // UTF-16: conversione dell'intero file, se di dimensioni ragionevoli
                    let rest = (try? h.read(upToCount: 32 << 20)) ?? Data()
                    return String(data: d + rest, encoding: .utf16).flatMap { match(re, $0) }
                }
                if d.prefix(4096).contains(0) { return nil }
            }
            // si tiene da parte l'ultima riga incompleta
            carry = Data()
            if d.count == 1 << 20, let cut = block.lastIndex(of: 0x0A), block.count < 8 << 20 {
                carry = Data(block[block.index(after: cut)...])
                block = Data(block[...cut])
            }
            let text = String(data: block, encoding: .utf8) ?? String(decoding: block, as: UTF8.self)
            if let m = match(re, text) { return m }
        }
        if !carry.isEmpty { return match(re, String(decoding: carry, as: UTF8.self)) }
        return nil
    }

    private static func match(_ re: NSRegularExpression, _ text: String) -> String? {
        guard let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range, in: text) else { return nil }
        let line = text[text.lineRange(for: r)].trimmingCharacters(in: .whitespacesAndNewlines)
        return String(line.prefix(200))
    }
}

// MARK: Spazio occupato

/// Spazio occupato da una cartella, sottocartella per sottocartella.
struct DiskUsageNode: Identifiable {
    let url: URL
    let isDirectory: Bool
    var bytes: Int64
    var files: Int
    var id: String { url.path }

    /// Dimensione di ogni elemento diretto di `folder`, dal più grande.
    static func children(of folder: URL, isCancelled: () -> Bool = { false }) -> [DiskUsageNode] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey]
        let fm = FileManager.default
        var out: [DiskUsageNode] = []
        for u in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? [] {
            if isCancelled() { return out }
            let v = try? u.resourceValues(forKeys: Set(keys))
            var node = DiskUsageNode(url: u, isDirectory: v?.isDirectory == true, bytes: 0, files: 0)
            if node.isDirectory {
                let en = fm.enumerator(at: u, includingPropertiesForKeys: keys)
                while let f = en?.nextObject() as? URL {
                    if isCancelled() { return out }
                    let fv = try? f.resourceValues(forKeys: Set(keys))
                    if fv?.isDirectory == true { continue }
                    node.bytes += Int64(fv?.totalFileAllocatedSize ?? fv?.fileSize ?? 0)
                    node.files += 1
                }
            } else {
                node.bytes = Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0)
                node.files = 1
            }
            out.append(node)
        }
        return out.sorted { $0.bytes > $1.bytes }
    }

    /// I file più grandi, ovunque si trovino dentro `folder`.
    static func largestFiles(in folder: URL, count: Int = 50, isCancelled: () -> Bool = { false }) -> [DiskUsageNode] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .totalFileAllocatedSizeKey]
        var out: [DiskUsageNode] = []
        let en = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys)
        while let f = en?.nextObject() as? URL, !isCancelled() {
            let v = try? f.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true { continue }
            out.append(DiskUsageNode(url: f, isDirectory: false, bytes: Int64(v?.totalFileAllocatedSize ?? v?.fileSize ?? 0), files: 1))
            if out.count > count * 20 { out = Array(out.sorted { $0.bytes > $1.bytes }.prefix(count)) }
        }
        return Array(out.sorted { $0.bytes > $1.bytes }.prefix(count))
    }
}

// MARK: Copia e spostamento con conflitti

enum ConflictChoice: String, CaseIterable, Identifiable {
    case keepBoth, replace, merge, skip
    var id: String { rawValue }
    var label: String {
        switch self {
        case .keepBoth: return "Mantieni entrambi"
        case .replace: return "Sostituisci"
        case .merge: return "Unisci le cartelle"
        case .skip: return "Salta"
        }
    }
}

struct TransferItem { let source: URL; let destination: URL; var choice: ConflictChoice = .keepBoth }

enum Transfer {
    /// Vero se nella cartella di arrivo c'è già un elemento diverso con lo stesso nome.
    static func conflicts(_ source: URL, in dir: URL) -> Bool {
        let dst = dir.appendingPathComponent(source.lastPathComponent)
        guard exists(dst) else { return false }
        return CanonicalPath.of(source.deletingLastPathComponent()) != CanonicalPath.of(dir)
    }

    static func exists(_ url: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil }

    static func isFolder(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
    }

    /// Copia o sposta un elemento. Restituisce la posizione finale, nil se è stato saltato.
    static func perform(_ item: TransferItem, move: Bool, progress: ArchiveProgress) throws -> URL? {
        let fm = FileManager.default
        let src = item.source
        var dst = item.destination
        let dir = dst.deletingLastPathComponent()
        if CanonicalPath.of(src.deletingLastPathComponent()) == CanonicalPath.of(dir), src.lastPathComponent == dst.lastPathComponent {
            if move { return src }
            dst = FileOps.uniqueURL(dst)
        }
        if isFolder(src), CanonicalPath.relative(dir, to: src) != nil {
            throw ArchiveError.io("Non puoi \(move ? "spostare" : "copiare") «\(src.lastPathComponent)» dentro sé stessa.")
        }
        if exists(dst) {
            switch item.choice {
            case .skip: return nil
            case .keepBoth: dst = FileOps.uniqueURL(dst)
            case .merge where isFolder(src) && isFolder(dst):
                for child in try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil) {
                    try progress.check()
                    _ = try perform(TransferItem(source: child, destination: dst.appendingPathComponent(child.lastPathComponent), choice: .merge),
                                    move: move, progress: progress)
                }
                if move, (try fm.contentsOfDirectory(atPath: src.path)).isEmpty { try fm.removeItem(at: src) }
                return dst
            case .replace, .merge:
                // non si può sostituire una cartella con qualcosa che contiene
                guard CanonicalPath.relative(src, to: dst) == nil else {
                    throw ArchiveError.io("«\(src.lastPathComponent)» si trova dentro l'elemento da sostituire.")
                }
                // l'originale resta da parte finché la copia non è completa
                let backup = dir.appendingPathComponent(".izeta-\(UUID().uuidString)")
                try fm.moveItem(at: dst, to: backup)
                do {
                    if move { try fm.moveItem(at: src, to: dst) } else { try fm.copyItem(at: src, to: dst) }
                } catch {
                    try? fm.removeItem(at: dst)
                    try? fm.moveItem(at: backup, to: dst)
                    throw error
                }
                try? fm.removeItem(at: backup)
                return dst
            }
        }
        if move { try fm.moveItem(at: src, to: dst) } else { try fm.copyItem(at: src, to: dst) }
        return dst
    }
}
