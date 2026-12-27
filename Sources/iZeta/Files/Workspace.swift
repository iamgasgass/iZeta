import Foundation
import UniformTypeIdentifiers

/// Cartelle dell'app. "Documents" è visibile nell'app File ("Sul mio iPhone › iZeta").
enum Workspace {
    static let documents: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    static var temp: URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("iZeta", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Anteprime di voci d'archivio (svuotata all'avvio).
    static var previewCache: URL {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Anteprime", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Cestino interno: gli elementi eliminati restano recuperabili per 30 giorni.
    static var trash: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cestino", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static var inbox: URL { documents.appendingPathComponent("Inbox", isDirectory: true) }

    static func relativePath(_ url: URL) -> String {
        let base = FileOps.canonicalPath(documents)
        let p = FileOps.canonicalPath(url)
        if p == base { return "" }
        return p.hasPrefix(base + "/") ? String(p.dropFirst(base.count + 1)) : p
    }

    /// Percorso leggibile: "iZeta/Cartella" oppure quello completo per le cartelle esterne.
    static func displayPath(_ url: URL) -> String {
        let rel = relativePath(url)
        return rel.hasPrefix("/") ? rel : (rel.isEmpty ? "iZeta" : "iZeta/" + rel)
    }

    static func url(forRelative rel: String) -> URL {
        // i percorsi assoluti indicano elementi fuori dalla libreria (cartelle esterne)
        rel.hasPrefix("/") ? URL(fileURLWithPath: rel) : (rel.isEmpty ? documents : documents.appendingPathComponent(rel))
    }

    static func cleanTemporaryFiles() {
        let fm = FileManager.default
        try? fm.removeItem(at: temp)
        try? fm.removeItem(at: previewCache)
        // cestino: elimina definitivamente dopo 30 giorni
        if let items = try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: [.addedToDirectoryDateKey]) {
            for u in items {
                let d = (try? u.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate ?? Date()
                if Date().timeIntervalSince(d) > 30 * 86_400 { try? fm.removeItem(at: u) }
            }
        }
    }

    /// Spazio libero e totale del dispositivo.
    static func capacity() -> (free: Int64, total: Int64) {
        let v = try? documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        return (v?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v?.volumeTotalCapacity ?? 0))
    }
}

/// Operazioni sui file con nomi univoci ("Foto 2.jpg").
enum FileOps {
    static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let (base, ext) = splitName(url.lastPathComponent)
        var i = 2
        while true {
            let cand = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)")
            if !fm.fileExists(atPath: cand.path) { return cand }
            i += 1
        }
    }

    /// Separa nome ed estensione riconoscendo le doppie (".tar.gz").
    static func splitName(_ name: String) -> (String, String) {
        let lower = name.lowercased()
        for double in ["tar.gz", "tar.bz2", "tar.xz", "tar.lz4", "tar.lzma", "tar.z", "tar.br", "tar.zst", "tar.lz", "tar.lzfse"] where lower.hasSuffix("." + double) {
            return (String(name.dropLast(double.count + 1)), String(name.suffix(double.count)))
        }
        let ns = name as NSString
        if ns.pathExtension.isEmpty || name.hasPrefix(".") && ns.pathExtension == String(name.dropFirst()) { return (name, "") }
        return (ns.deletingPathExtension, ns.pathExtension)
    }

    /// Nome dell'archivio senza estensioni, anche per le parti ("foto.7z.001", "film.part1.rar" → "foto", "film").
    static func archiveBaseName(_ url: URL) -> String {
        if Volumes.isPart(url) { return splitName(url.deletingPathExtension().lastPathComponent).0 }
        let base = splitName(url.lastPathComponent).0
        guard url.pathExtension.lowercased() == "rar",
              let r = base.range(of: #"\.part\d+$"#, options: [.regularExpression, .caseInsensitive]) else { return base }
        return String(base[..<r.lowerBound])
    }

    /// Percorso canonico confrontabile. Su iOS la stessa cartella può arrivare come
    /// "/private/var/…" o "/var/…" a seconda dell'API che ha prodotto l'URL: si risolve la parte
    /// esistente del percorso (anche se il file finale non esiste ancora) e si riattacca il resto.
    static func canonicalPath(_ url: URL) -> String { CanonicalPath.of(url) }

    /// Vero se `url` si trova dentro `dir` (o coincide, con `orSame`).
    static func isInside(_ url: URL, _ dir: URL, orSame: Bool = false) -> Bool {
        let p = canonicalPath(url), d = canonicalPath(dir)
        return p.hasPrefix(d + "/") || (orSame && p == d)
    }

    static func sameLocation(_ a: URL, _ b: URL) -> Bool { canonicalPath(a) == canonicalPath(b) }

    static func copy(_ src: URL, into dir: URL) throws -> URL {
        let dst = uniqueURL(dir.appendingPathComponent(src.lastPathComponent))
        try FileManager.default.copyItem(at: src, to: dst)
        return dst
    }

    static func move(_ src: URL, into dir: URL) throws -> URL {
        if sameLocation(src.deletingLastPathComponent(), dir) { return src }
        if isInside(dir, src, orSame: true) {
            throw ArchiveError.io("Non puoi spostare una cartella dentro sé stessa.")
        }
        let dst = uniqueURL(dir.appendingPathComponent(src.lastPathComponent))
        try FileManager.default.moveItem(at: src, to: dst)
        return dst
    }

    static func rename(_ src: URL, to newName: String) throws -> URL {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !clean.isEmpty, clean != ".", clean != ".." else { throw ArchiveError.io("Nome non valido.") }
        let dst = src.deletingLastPathComponent().appendingPathComponent(clean)
        if dst.path == src.path { return src }
        if FileManager.default.fileExists(atPath: dst.path), dst.path.lowercased() != src.path.lowercased() {
            throw ArchiveError.io("Esiste già un elemento chiamato «\(clean)».")
        }
        try FileManager.default.moveItem(at: src, to: dst)
        return dst
    }

    static func moveToTrash(_ url: URL) throws {
        let holder = Workspace.trash.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: holder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: holder.appendingPathComponent(url.lastPathComponent))
        let origin = Workspace.relativePath(url.deletingLastPathComponent())
        try? Data(origin.utf8).write(to: holder.appendingPathComponent(".origin"))
    }

    static func duplicate(_ url: URL) throws -> URL {
        let (base, ext) = splitName(url.lastPathComponent)
        var dst = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(base) copia" : "\(base) copia.\(ext)")
        dst = uniqueURL(dst)
        try FileManager.default.copyItem(at: url, to: dst)
        return dst
    }

    /// Dimensione ricorsiva (per le cartelle).
    static func size(of url: URL) -> Int64 {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey, .fileSizeKey])
        if v?.isDirectory != true { return Int64(v?.fileSize ?? 0) }
        var total: Int64 = 0
        let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
        while let u = en?.nextObject() as? URL {
            total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    /// Copia un file ricevuto da altre app (anche con accesso temporaneo) nella cartella indicata.
    static func importExternal(_ url: URL, into dir: URL, move: Bool = false) throws -> URL {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var err: NSError?
        var result: URL?
        var inner: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &err) { readURL in
            do {
                let dst = uniqueURL(dir.appendingPathComponent(url.lastPathComponent))
                if move, readURL.path.hasPrefix(Workspace.documents.path) {
                    try FileManager.default.moveItem(at: readURL, to: dst)
                } else {
                    try FileManager.default.copyItem(at: readURL, to: dst)
                }
                result = dst
            } catch { inner = error }
        }
        if let e = err ?? inner as NSError? { throw e }
        guard let result else { throw ArchiveError.io("importazione non riuscita") }
        return result
    }
}

extension Int64 {
    var byteString: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
