import Foundation

/// Archivi divisi in parti: serie numerate (".001", ".002", …), ZIP divisi (".z01" … ".zip") e
/// RAR multivolume (che il motore RAR segue da solo a partire dalla prima parte).
enum Volumes {
    struct Series {
        let parts: [URL]
        /// Nome del file intero ("foto.7z").
        let joinedName: String
        /// ZIP diviso: gli indici dell.archivio contano le parti.
        let isSplitZip: Bool
    }

    /// Dimensioni proposte per la divisione, in byte.
    static let presets: [(label: String, bytes: Int64)] = [
        ("10 MB", 10_000_000), ("25 MB (e-mail)", 25_000_000), ("100 MB", 100_000_000),
        ("700 MB (CD)", 700_000_000), ("2 GB", 2_000_000_000), ("4 GB (FAT32)", 4_000_000_000),
    ]

    private static func isNumbered(_ ext: String) -> Bool {
        ext.count == 3 && ext.allSatisfy { $0.isASCII && $0.isNumber } && ext != "000"
    }

    /// Vero per una parte di una serie numerata (".001", o un'altra con la prima accanto).
    static func isPart(_ url: URL) -> Bool {
        guard isNumbered(url.pathExtension) else { return false }
        return url.pathExtension == "001"
            || FileManager.default.fileExists(atPath: url.deletingPathExtension().appendingPathExtension("001").path)
    }

    /// Le parti presenti accanto a `url`, o nil se non è un archivio diviso.
    /// Lancia un errore se manca una parte intermedia.
    static func series(for url: URL) throws -> Series? {
        let fm = FileManager.default
        let ext = url.pathExtension
        let base = url.deletingPathExtension()
        if isNumbered(ext) {
            // "foto.123" senza una "foto.001" può essere un file qualsiasi
            guard isPart(url) || ArchiveFormat.fromExtension(base) != nil else { return nil }
            func part(_ i: Int) -> URL { base.appendingPathExtension(String(format: "%03d", i)) }
            var parts: [URL] = []
            while fm.fileExists(atPath: part(parts.count + 1).path) { parts.append(part(parts.count + 1)) }
            let wanted = Int(ext) ?? 1
            guard !parts.isEmpty, wanted <= parts.count else {
                throw ArchiveError.io("Manca la parte «\(part(parts.count + 1).lastPathComponent)». Metti tutte le parti nella stessa cartella.")
            }
            return Series(parts: parts, joinedName: base.lastPathComponent, isSplitZip: false)
        }
        // ZIP divisi: ".z01", ".z02", … e ".zip" come ultima parte
        let lower = ext.lowercased()
        let isZ = lower.count == 3 && lower.first == "z" && lower.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
        guard isZ || lower == "zip" else { return nil }
        func existing(_ e: String) -> URL? {
            [e, e.uppercased()].map { base.appendingPathExtension($0) }.first { fm.fileExists(atPath: $0.path) }
        }
        var parts: [URL] = []
        while let p = existing(String(format: "z%02d", parts.count + 1)) { parts.append(p) }
        if parts.isEmpty && !isZ { return nil }
        guard !parts.isEmpty else {
            throw ArchiveError.io("Manca la parte «\(base.lastPathComponent).z01». Metti tutte le parti nella stessa cartella.")
        }
        guard let last = existing("zip") else {
            throw ArchiveError.io("Manca l'ultima parte «\(base.lastPathComponent).zip». Metti tutte le parti nella stessa cartella.")
        }
        return Series(parts: parts + [last], joinedName: base.lastPathComponent + ".zip", isSplitZip: true)
    }

    /// Per i RAR multivolume restituisce la prima parte ("film.part03.rar" → "film.part01.rar", "film.r05" → "film.rar").
    static func firstRarPart(_ url: URL) -> URL {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        if let r = name.range(of: #"\.part\d+\.rar$"#, options: [.regularExpression, .caseInsensitive]) {
            let digits = name[r].filter(\.isNumber).count
            let stem = String(name[..<r.lowerBound])
            for width in [digits, 1, 2, 3] {
                let first = dir.appendingPathComponent(stem + ".part" + String(repeating: "0", count: max(0, width - 1)) + "1.rar")
                if fm.fileExists(atPath: first.path) { return first }
            }
        }
        if url.pathExtension.range(of: #"^[r-s]\d\d$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            for e in ["rar", "RAR"] {
                let first = url.deletingPathExtension().appendingPathExtension(e)
                if fm.fileExists(atPath: first.path) { return first }
            }
        }
        return url
    }

    /// Unisce le parti in un solo file. Restituisce la posizione iniziale di ogni parte.
    @discardableResult
    static func join(_ parts: [URL], to destination: URL, progress: ArchiveProgress) throws -> [UInt64] {
        let total = Double(max(1, parts.reduce(Int64(0)) { $0 + fileSize($1) }))
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let out = try FileHandle(forWritingTo: destination)
        var starts: [UInt64] = []
        var written: UInt64 = 0
        do {
            for p in parts {
                starts.append(written)
                let input = try FileHandle(forReadingFrom: p)
                defer { try? input.close() }
                while let d = try input.read(upToCount: 1 << 20), !d.isEmpty {
                    try progress.check()
                    try out.write(contentsOf: d)
                    written += UInt64(d.count)
                    progress.update(Double(written) / total, p.lastPathComponent)
                }
            }
            try out.close()
        } catch {
            try? out.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return starts
    }

    /// Divide un file in parti ".001", ".002", … accanto all'originale (compatibili con 7-Zip, WinRAR e Keka).
    @discardableResult
    static func split(_ url: URL, partSize: Int64, progress: ArchiveProgress) throws -> [URL] {
        let size = fileSize(url)
        guard partSize > 0, size > partSize else { throw ArchiveError.io("Il file è già più piccolo di una parte.") }
        guard (size + partSize - 1) / partSize <= 999 else { throw ArchiveError.io("Servirebbero più di 999 parti: scegli una dimensione più grande.") }
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url.path + ".001") else {
            throw ArchiveError.io("Esiste già «\(url.lastPathComponent).001».")
        }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var parts: [URL] = []
        var done: Int64 = 0
        do {
            while done < size {
                let part = URL(fileURLWithPath: url.path + String(format: ".%03d", parts.count + 1))
                fm.createFile(atPath: part.path, contents: nil)
                parts.append(part)
                let out = try FileHandle(forWritingTo: part)
                defer { try? out.close() }
                var left = min(partSize, size - done)
                while left > 0 {
                    try progress.check()
                    guard let d = try input.read(upToCount: Int(min(left, 1 << 20))), !d.isEmpty else {
                        throw ArchiveError.io("lettura interrotta di «\(url.lastPathComponent)»")
                    }
                    try out.write(contentsOf: d)
                    left -= Int64(d.count)
                    done += Int64(d.count)
                    progress.update(Double(done) / Double(size), part.lastPathComponent)
                }
            }
        } catch {
            for p in parts { try? fm.removeItem(at: p) }
            throw error
        }
        return parts
    }

    private static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
