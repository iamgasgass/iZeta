import Foundation
import PLzmaSDK
import SWCompression

typealias PZDecoder = PLzmaSDK.Decoder
typealias PZEncoder = PLzmaSDK.Encoder
typealias PZPath = PLzmaSDK.Path
typealias PZSize = PLzmaSDK.Size
typealias PZException = PLzmaSDK.Exception

/// 7-Zip completo, anche cifrato con AES-256.
///
/// I due motori lavorano insieme:
/// - **PLzmaSDK** (LZMA SDK): elenco, estrazione in streaming su disco e test di integrità.
///   Gestisce gli archivi cifrati, compresi quelli con l'elenco dei file nascosto. Supporta
///   LZMA, LZMA2, PPMd, i filtri BCJ, BCJ2, ARM, ARM64 e Delta e i blocchi solidi.
/// - **SWCompression**: aggiunge permessi e collegamenti simbolici all'elenco. Fa anche da
///   riserva per i 7z non cifrati con BZip2 o Deflate, codec che PLzmaSDK non include.
final class SevenZipReader: ArchiveReader {
    let format: ArchiveFormat = .sevenZip
    private(set) var entries: [ArchiveEntry] = []
    /// Vero se anche l'elenco dei file è cifrato: serve la password già per aprirlo.
    let headersEncrypted: Bool
    private let url: URL
    private let headerPassword: String?
    /// Indice nell'archivio (PLzmaSDK) di ogni voce, se il motore principale è disponibile.
    private var plzmaIndex: [Int: PZSize] = [:]
    private let swAvailable: Bool
    private var swCache: [String: Data]?
    /// File già decompressi in blocco da `prepare`, consumati da `read`.
    private var staged: [Int: URL] = [:]
    private var stageDir: URL?
    private var verifiedPasswords: [String: Bool] = [:]
    private let lock = NSLock()

    init(url: URL, password: String? = nil) throws {
        self.url = url
        let pw = (password?.isEmpty ?? true) ? nil : password

        var encryptedHeader = SevenZipProbe.headerIsEncrypted(url)
        var swInfos: [SevenZipEntryInfo]?
        var swError: Error?
        var decoder: PZDecoder?
        var plzmaError: Error?

        if !encryptedHeader {
            do {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                swInfos = try SevenZipContainer.info(container: data)
            } catch {
                swError = error
            }
            do { decoder = try SevenZipEngine.openDecoder(url, password: nil) } catch { plzmaError = error }
            // Riserva: se nessuno dei due legge l'elenco perché è cifrato, serve la password.
            if decoder == nil, swInfos == nil, case .encryptionNotSupported? = swError as? SevenZipError {
                encryptedHeader = true
            }
        }

        if encryptedHeader {
            guard let pw else {
                throw ArchiveError.passwordRequired
            }
            do {
                decoder = try SevenZipEngine.openDecoder(url, password: pw)
            } catch {
                // Il formato non ha un verificatore: l'unico segnale di una password sbagliata
                // è un elenco che non si decifra.
                throw ArchiveError.wrongPassword
            }
        }
        headersEncrypted = encryptedHeader
        headerPassword = encryptedHeader ? pw : nil
        swAvailable = swInfos != nil

        guard decoder != nil || swInfos != nil else {
            if let swError { throw ArchiveError.corrupted("7z: \(swError)") }
            throw ArchiveError.corrupted("7z: \(SevenZipEngine.describe(plzmaError))")
        }

        // Metadati extra da SWCompression (permessi, tipo), indicizzati per percorso.
        var swByPath: [String: SevenZipEntryInfo] = [:]
        for info in swInfos ?? [] where !info.isAnti {
            let p = ArchiveEntry.normalize(info.name)
            if !p.isEmpty, swByPath[p] == nil { swByPath[p] = info }
        }

        var seen = Set<String>()
        if let decoder {
            let count = try SevenZipEngine.wrap { try decoder.count() }
            var i: PZSize = 0
            while i < count {
                defer { i += 1 }
                let item = try SevenZipEngine.wrap { try decoder.item(at: i) }
                let raw = (try? item.path().description) ?? ""
                let p = ArchiveEntry.normalize(raw)
                guard !p.isEmpty, !seen.contains(p) else { continue }
                seen.insert(p)
                let sw = swByPath[p]
                let isDir = item.isDir || sw?.type == .directory
                var e = ArchiveEntry(id: entries.count, path: p, isDirectory: isDir, size: isDir ? 0 : Int64(item.size))
                if !isDir, item.packSize > 0 { e.compressedSize = Int64(item.packSize) }
                let mtime = item.modificationDate
                e.modified = sw?.modificationTime ?? (mtime.timeIntervalSince1970 > 0 ? mtime : nil)
                e.isEncrypted = !isDir && (item.encrypted || encryptedHeader)
                let crc = item.crc32
                e.crc = sw?.crc ?? (crc != 0 ? crc : nil)
                e.isSymlink = sw?.type == .symbolicLink
                e.permissions = sw?.permissions.map { UInt16(truncatingIfNeeded: $0.rawValue) }
                e.method = isDir ? nil : (e.isEncrypted ? "7z · AES-256" : "7z")
                plzmaIndex[e.id] = item.index
                entries.append(e)
            }
        } else if let swInfos {
            for info in swInfos where !info.isAnti {
                let p = ArchiveEntry.normalize(info.name)
                guard !p.isEmpty, !seen.contains(p) else { continue }
                seen.insert(p)
                let isDir = info.type == .directory
                var e = ArchiveEntry(id: entries.count, path: p, isDirectory: isDir, size: Int64(info.size ?? 0))
                e.modified = info.modificationTime
                e.crc = info.crc
                e.isSymlink = info.type == .symbolicLink
                e.permissions = info.permissions.map { UInt16(truncatingIfNeeded: $0.rawValue) }
                e.method = isDir ? nil : "7z"
                entries.append(e)
            }
        }
    }

    deinit { discardPrepared() }

    // MARK: Password

    func checkPassword(_ password: String) -> Bool {
        guard !password.isEmpty else { return false }
        if let known = lock.withLock({ verifiedPasswords[password] }) { return known }
        let ok: Bool
        if headersEncrypted {
            ok = password == headerPassword || (try? SevenZipEngine.openDecoder(url, password: password)) != nil
        } else if let probe = entries.filter({ $0.isEncrypted && $0.size > 0 && plzmaIndex[$0.id] != nil })
                    .min(by: { $0.size < $1.size }), let index = plzmaIndex[probe.id] {
            // 7-Zip non memorizza un verificatore: si prova a decifrare la voce più piccola.
            ok = (try? SevenZipEngine.test(url, password: password, indices: [index], progress: ArchiveProgress())) == true
        } else {
            ok = true
        }
        lock.withLock { verifiedPasswords[password] = ok }
        return ok
    }

    private func effectivePassword(_ password: String?) -> String? {
        if let password, !password.isEmpty { return password }
        return headerPassword
    }

    /// Traduce un errore del motore tenendo conto della cifratura.
    private func mapFailure(_ error: Error, encrypted: Bool, password: String?) -> ArchiveError {
        if let e = error as? ArchiveError, e == .cancelled || e == .passwordRequired || e == .wrongPassword { return e }
        if encrypted {
            guard let password else { return .passwordRequired }
            if !checkPassword(password) { return .wrongPassword }
        }
        if let e = error as? ArchiveError { return e }
        return .corrupted("7z: \(SevenZipEngine.describe(error))")
    }

    // MARK: Estrazione

    /// Decomprime in un solo passaggio tutte le voci richieste: negli archivi solidi evita di
    /// ridecomprimere lo stesso blocco per ogni file.
    func prepare(_ selection: [ArchiveEntry], password: String?, progress: ArchiveProgress) throws {
        let pw = effectivePassword(password)
        let already = lock.withLock { Set(staged.keys) }
        let wanted = selection.filter { !$0.isDirectory && !$0.isSymlink && $0.size > 0
            && plzmaIndex[$0.id] != nil && !already.contains($0.id) }
        guard wanted.count > 1 else { return }
        let encrypted = wanted.contains(where: \.isEncrypted)
        if encrypted && pw == nil { throw ArchiveError.passwordRequired }
        let dir = Workspace.temp.appendingPathComponent("7z-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var targets: [(index: PZSize, file: URL, id: Int)] = []
        for e in wanted { targets.append((plzmaIndex[e.id]!, dir.appendingPathComponent("\(e.id)"), e.id)) }
        do {
            try SevenZipEngine.extract(url, password: pw, targets: targets.map { ($0.index, $0.file) },
                                       progress: progress, label: url.lastPathComponent)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            let mapped = mapFailure(error, encrypted: encrypted, password: pw)
            if mapped == .cancelled || mapped == .passwordRequired || mapped == .wrongPassword { throw mapped }
            // Altri problemi (es. codec non incluso o file danneggiato): si prosegue voce per voce,
            // con la riserva SWCompression e la segnalazione puntuale dei file guasti.
            return
        }
        let old: URL? = lock.withLock {
            let o = stageDir
            stageDir = dir
            for t in targets { staged[t.id] = t.file }
            return o
        }
        if let old, old != dir { try? FileManager.default.removeItem(at: old) }
    }

    func discardPrepared() {
        let dir: URL? = lock.withLock {
            let d = stageDir
            stageDir = nil
            staged = [:]
            return d
        }
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    func read(_ entry: ArchiveEntry, password: String?, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        guard !entry.isDirectory else { return }
        try progress.check()
        let pw = effectivePassword(password)

        if let file = lock.withLock({ staged.removeValue(forKey: entry.id) }) {
            defer { try? FileManager.default.removeItem(at: file) }
            try Self.stream(file, expected: entry, progress: progress, sink: sink)
            return
        }
        if let index = plzmaIndex[entry.id] {
            if entry.size == 0 { return }
            if entry.isEncrypted && pw == nil { throw ArchiveError.passwordRequired }
            let file = Workspace.temp.appendingPathComponent("7z-item-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                try SevenZipEngine.extract(url, password: pw, targets: [(index, file)], progress: progress, label: entry.name)
            } catch {
                if let e = error as? ArchiveError, e == .cancelled { throw e }
                if entry.isEncrypted || !swAvailable { throw mapFailure(error, encrypted: entry.isEncrypted, password: pw) }
                try readWithSWCompression(entry, progress: progress, sink: sink)
                return
            }
            try Self.stream(file, expected: entry, progress: progress, sink: sink)
            return
        }
        try readWithSWCompression(entry, progress: progress, sink: sink)
    }

    private static func stream(_ file: URL, expected entry: ArchiveEntry, progress: ArchiveProgress,
                               sink: (Data) throws -> Void) throws {
        guard FileManager.default.fileExists(atPath: file.path) else {
            if entry.size == 0 { return }
            throw ArchiveError.corrupted("dati mancanti per «\(entry.name)»")
        }
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var total: Int64 = 0
        while true {
            try progress.check()
            guard let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            total += Int64(chunk.count)
            try sink(chunk)
        }
        if entry.size > 0 && total != entry.size {
            throw ArchiveError.corrupted("«\(entry.name)»: \(total) byte invece di \(entry.size)")
        }
    }

    // MARK: Riserva SWCompression (7z non cifrati con BZip2 o Deflate)

    private func loadSW() throws -> [String: Data] {
        if let cached = lock.withLock({ swCache }) { return cached }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var map: [String: Data] = [:]
        do {
            for e in try SevenZipContainer.open(container: data) {
                if let d = e.data { map[ArchiveEntry.normalize(e.info.name)] = d }
            }
        } catch SevenZipError.encryptionNotSupported {
            throw ArchiveError.passwordRequired
        } catch {
            throw ArchiveError.corrupted("7z: \(error)")
        }
        lock.withLock { swCache = map }
        return map
    }

    private func readWithSWCompression(_ entry: ArchiveEntry, progress: ArchiveProgress, sink: (Data) throws -> Void) throws {
        guard swAvailable else { throw ArchiveError.corrupted("7z: impossibile leggere «\(entry.name)»") }
        let map = try loadSW()
        guard let d = map[entry.path] else {
            if entry.size == 0 { return }
            throw ArchiveError.corrupted("dati mancanti per «\(entry.name)»")
        }
        if let crc = entry.crc, CRC32.checksum(d) != crc { throw ArchiveError.crcMismatch(entry.name) }
        var off = 0
        while off < d.count {
            try progress.check()
            let n = min(1 << 20, d.count - off)
            try sink(d.subdata(in: (d.startIndex + off)..<(d.startIndex + off + n)))
            off += n
        }
    }

    // MARK: Test di integrità

    /// Verifica l'archivio senza scrivere su disco. Restituisce `nil` quando conviene la verifica
    /// voce per voce (motore principale non disponibile o codec non incluso).
    func integrityTest(password: String?, progress: ArchiveProgress) throws -> [(String, String)]? {
        let all = entries.filter { !$0.isDirectory && !$0.isSymlink && $0.size > 0 }
        let files = all.filter { plzmaIndex[$0.id] != nil }
        guard !files.isEmpty, files.count == all.count else { return nil }
        let pw = effectivePassword(password)
        let encrypted = files.contains(where: \.isEncrypted)
        if encrypted && pw == nil { throw ArchiveError.passwordRequired }
        let ok: Bool
        do {
            ok = try SevenZipEngine.test(url, password: pw, indices: files.map { plzmaIndex[$0.id]! }, progress: progress)
        } catch {
            let mapped = mapFailure(error, encrypted: encrypted, password: pw)
            if mapped == .cancelled || mapped == .passwordRequired || mapped == .wrongPassword { throw mapped }
            if !encrypted && swAvailable { return nil }
            // Individua i file guasti uno per uno.
            var problems: [(String, String)] = []
            for (n, f) in files.enumerated() {
                try progress.check()
                progress.update(Double(n) / Double(files.count), f.name)
                let good = (try? SevenZipEngine.test(url, password: pw, indices: [plzmaIndex[f.id]!],
                                                     progress: ArchiveProgress())) == true
                if !good { problems.append((f.path, ArchiveError.crcMismatch(f.name).localizedDescription)) }
            }
            if problems.isEmpty { problems.append((url.lastPathComponent, mapped.localizedDescription)) }
            progress.update(1)
            return problems
        }
        guard ok else { throw ArchiveError.cancelled }
        progress.update(1)
        return []
    }
}

// MARK: - Motore PLzmaSDK

enum SevenZipEngine {
    /// Inoltra l'avanzamento all'interfaccia e interrompe il motore quando l'utente annulla.
    private final class Relay: DecoderDelegate, EncoderDelegate {
        let progress: ArchiveProgress
        let label: String
        weak var decoder: PZDecoder?
        weak var encoder: PZEncoder?
        private let lock = NSLock()
        private var aborted = false

        init(progress: ArchiveProgress, label: String) {
            self.progress = progress
            self.label = label
        }

        private func report(_ value: Double, _ path: String) {
            if progress.isCancelled {
                let first: Bool = lock.withLock {
                    defer { aborted = true }
                    return !aborted
                }
                guard first else { return }
                try? decoder?.abort()
                try? encoder?.abort()
                return
            }
            progress.update(value, path.isEmpty ? label : (path as NSString).lastPathComponent)
        }

        func decoder(decoder: PZDecoder, path: String, progress: Double) { report(progress, path) }
        func encoder(encoder: PZEncoder, path: String, progress: Double) { report(progress, path) }
    }

    static func describe(_ error: Error?) -> String {
        guard let error else { return "formato non riconosciuto" }
        if let e = error as? PZException {
            let parts = [e.what, e.reason].filter { !$0.isEmpty }
            return parts.isEmpty ? "errore \(e.code)" : parts.joined(separator: " – ")
        }
        return error.localizedDescription
    }

    /// Esegue una chiamata del motore convertendo le eccezioni in `ArchiveError`.
    static func wrap<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let e as ArchiveError {
            throw e
        } catch {
            throw ArchiveError.corrupted("7z: \(describe(error))")
        }
    }

    static func openDecoder(_ url: URL, password: String?, delegate: DecoderDelegate? = nil) throws -> PZDecoder {
        let decoder = try PZDecoder(stream: try InStream(path: try PZPath(url.path)), fileType: .sevenZ, delegate: delegate)
        if let password, !password.isEmpty { try decoder.setPassword(password) }
        guard try decoder.open() else { throw ArchiveError.cancelled }
        return decoder
    }

    /// Estrae le voci indicate (indice nell'archivio → file di destinazione) in un solo passaggio.
    static func extract(_ url: URL, password: String?, targets: [(PZSize, URL)], progress: ArchiveProgress,
                        label: String) throws {
        try progress.check()
        let relay = Relay(progress: progress, label: label)
        let decoder = try openDecoder(url, password: password, delegate: relay)
        relay.decoder = decoder
        let pairs = try ItemOutStreamArray(capacity: PZSize(targets.count))
        for (index, file) in targets {
            try pairs.add(item: try decoder.item(at: index), stream: try OutStream(path: try PZPath(file.path)))
        }
        let ok = try withExtendedLifetime(relay) { try decoder.extract(itemsToStreams: pairs) }
        if !ok || progress.isCancelled { throw ArchiveError.cancelled }
    }

    /// Decomprime senza scrivere (verifica CRC e, per i file cifrati, la password).
    static func test(_ url: URL, password: String?, indices: [PZSize], progress: ArchiveProgress) throws -> Bool {
        try progress.check()
        let relay = Relay(progress: progress, label: url.lastPathComponent)
        let decoder = try openDecoder(url, password: password, delegate: relay)
        relay.decoder = decoder
        let items = try ItemArray(capacity: PZSize(indices.count))
        for i in indices { try items.add(item: try decoder.item(at: i)) }
        let ok = try withExtendedLifetime(relay) { try decoder.test(items: items) }
        if progress.isCancelled { throw ArchiveError.cancelled }
        return ok
    }

    /// Crea un 7z (LZMA2). Con la password cifra il contenuto con AES-256 e, se richiesto, anche
    /// l'elenco dei file.
    static func create(_ destination: URL, entries: [(URL, String)], password: String?, encryptNames: Bool,
                       level: UInt8, solid: Bool, progress: ArchiveProgress) throws {
        try progress.check()
        let relay = Relay(progress: progress, label: destination.lastPathComponent)
        let encoder = try PZEncoder(stream: try OutStream(path: try PZPath(destination.path)), fileType: .sevenZ,
                                  method: .LZMA2, delegate: relay)
        relay.encoder = encoder
        try encoder.setCompressionLevel(min(9, level))
        try encoder.setShouldCreateSolidArchive(solid)
        try encoder.setShouldStoreModificationTime(true)
        if let password, !password.isEmpty {
            try encoder.setPassword(password)
            try encoder.setShouldEncryptContent(true)
            try encoder.setShouldEncryptHeader(encryptNames)
        }
        for (url, name) in entries {
            try encoder.add(path: try PZPath(url.path), mode: .default, archivePath: try PZPath(name))
        }
        let ok = try withExtendedLifetime(relay) { () throws -> Bool in
            guard try encoder.open() else { return false }
            return try encoder.compress()
        }
        if !ok || progress.isCancelled { throw ArchiveError.cancelled }
    }
}

// MARK: - Analisi dell'intestazione

enum SevenZipProbe {
    private static let signature: [UInt8] = [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]
    /// Identificatore del codec 7zAES (AES-256 + SHA-256).
    private static let aesCoder: [UInt8] = [0x06, 0xF1, 0x07, 0x01]

    /// Vero se l'elenco dei file è cifrato (opzione «Cifra i nomi dei file» di 7-Zip).
    ///
    /// In quel caso l'intestazione finale è codificata (kEncodedHeader, 0x17) e la cartella che
    /// la contiene usa il codec 7zAES, il cui identificatore compare in chiaro.
    static func headerIsEncrypted(_ url: URL) -> Bool {
        guard let f = try? RandomAccessFile(url: url),
              let start = try? f.read(at: 0, count: 32) else { return false }
        let b = [UInt8](start)
        guard Array(b.prefix(6)) == signature else { return false }
        func u64(_ o: Int) -> UInt64 { (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[o + $1]) << (8 * UInt64($1)) } }
        let offset = u64(12), size = u64(20)
        guard size > 0, size < 1 << 26, offset < f.size else { return false }
        let at = 32 + offset
        guard at <= f.size, size <= f.size - at,
              let header = try? f.read(at: at, count: Int(min(size, 1 << 20))) else { return false }
        let bytes = [UInt8](header)
        guard bytes.first == 0x17, bytes.count >= aesCoder.count else { return false }
        for i in 0...(bytes.count - aesCoder.count) where bytes[i] == aesCoder[0] {
            if Array(bytes[i..<(i + aesCoder.count)]) == aesCoder { return true }
        }
        return false
    }
}
