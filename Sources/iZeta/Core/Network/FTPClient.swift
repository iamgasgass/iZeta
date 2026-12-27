import Foundation

/// Client FTP e FTPS (TLS esplicito): connessioni passive, elenchi MLSD e LIST, nomi in qualsiasi codifica.
final class FTPClient: RemoteFileSystem {
    private let server: RemoteServer
    private let password: String
    private let delegate: RemoteSessionDelegate
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.waitsForConnectivity = false
        return URLSession(configuration: c, delegate: delegate, delegateQueue: nil)
    }()
    private var control: URLSessionStreamTask?
    private var pending = Data()
    private var features = Set<String>()
    private var extendedPassive = true
    private let mutex = AsyncMutex()
    private let timeout: TimeInterval = 30

    init(server: RemoteServer, password: String) {
        self.server = server
        self.password = password
        delegate = RemoteSessionDelegate(host: server.host, allowsUntrusted: server.allowsUntrustedCertificate)
        delegate.onUntrusted = { [weak self] in self?.certificateRefused() }
    }

    deinit { session.invalidateAndCancel() }

    private var secure: Bool { server.kind == .ftps }

    // MARK: Canale di controllo

    struct Reply { let code: Int; let lines: [String]; var text: String { lines.joined(separator: "\n") } }

    /// Attesa in corso sul canale di controllo: si interrompe se il certificato viene rifiutato.
    private let waitLock = NSLock()
    private var interrupt: ((Error) -> Void)?
    private var refused: Error?

    private func certificateRefused() {
        let f = waitLock.withLock { () -> ((Error) -> Void)? in
            refused = RemoteError.untrustedCertificate
            defer { interrupt = nil }
            return interrupt
        }
        f?(RemoteError.untrustedCertificate)
    }

    /// Dopo un certificato rifiutato URLSessionStreamTask può non richiamare più nessuno, neanche allo scadere
    /// del suo tempo massimo: il limite qui sotto non dipende da lui.
    private func waiting<T>(_ task: URLSessionStreamTask, _ seconds: TimeInterval, _ body: (ReplyOnce<T>) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            let once = ReplyOnce<T>(cont)
            let timer = DispatchWorkItem {
                once.finish(.failure(RemoteError.server("Il server non risponde.")))
                task.cancel()
            }
            once.arm(timer)
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds + 2, execute: timer)
            let already = waitLock.withLock { () -> Error? in
                interrupt = { once.finish(.failure($0)) }
                return refused
            }
            if let already { once.finish(.failure(already)) } else { body(once) }
        }
    }

    private func read(_ task: URLSessionStreamTask, max: Int, timeout: TimeInterval) async throws -> (Data, Bool) {
        try await waiting(task, timeout) { once in
            task.readData(ofMinLength: 1, maxLength: max, timeout: timeout) { data, eof, error in
                // alla chiusura regolare arrivano gli ultimi dati insieme alla fine del flusso
                if let error, !(eof || (data?.isEmpty == false)) { once.finish(.failure(error)) } else { once.finish(.success((data ?? Data(), eof))) }
            }
        }
    }

    private func write(_ task: URLSessionStreamTask, _ data: Data, timeout: TimeInterval) async throws {
        try await waiting(task, timeout) { (once: ReplyOnce<Void>) in
            task.write(data, timeout: timeout) { error in once.finish(error.map { .failure($0) } ?? .success(())) }
        }
    }

    private func decode(_ d: Data) -> String {
        String(data: d, encoding: server.encoding.encoding) ?? String(data: d, encoding: .utf8) ?? String(decoding: d, as: UTF8.self)
    }

    private func readLine() async throws -> String {
        guard let control else { throw RemoteError.notConnected }
        while true {
            if let nl = pending.firstIndex(of: 0x0A) {
                var line = Data(pending[pending.startIndex..<nl])
                pending = Data(pending[pending.index(after: nl)...])
                if line.last == 0x0D { line.removeLast() }
                return decode(line)
            }
            guard pending.count < 1 << 20 else { throw RemoteError.server("Risposta del server non valida.") }
            let (d, eof) = try await read(control, max: 16_384, timeout: timeout)
            pending.append(d)
            if d.isEmpty && eof { throw RemoteError.notConnected }
        }
    }

    /// Risposta completa: quelle su più righe iniziano con "123-" e finiscono con "123 ".
    private func reply() async throws -> Reply {
        let first = try await readLine()
        guard first.count >= 3, let code = Int(first.prefix(3)) else { throw RemoteError.server("Il server non risponde come un server FTP.") }
        var lines = [String(first.dropFirst(4))]
        if first.dropFirst(3).first == "-" {
            while true {
                let l = try await readLine()
                if l.hasPrefix("\(code) ") { lines.append(String(l.dropFirst(4))); break }
                lines.append(l)
            }
        }
        return Reply(code: code, lines: lines)
    }

    @discardableResult
    private func send(_ command: String, expecting ok: ClosedRange<Int>? = 200...399) async throws -> Reply {
        guard let control else { throw RemoteError.notConnected }
        // un nome con un ritorno a capo diventerebbe un secondo comando
        guard !command.contains(where: { $0.isNewline }) else { throw RemoteError.server("Nome non valido.") }
        guard let d = (command + "\r\n").data(using: server.encoding.encoding) else {
            throw RemoteError.server("Il nome contiene caratteri che la codifica \(server.encoding.label) non prevede.")
        }
        try await write(control, d, timeout: timeout)
        let r = try await reply()
        if let ok, !ok.contains(r.code) { throw Self.error(r) }
        return r
    }

    private static func error(_ r: Reply) -> RemoteError {
        r.code == 530 || r.code == 430 ? .authentication : .server("\(r.lines.last ?? "Errore") (\(r.code))")
    }

    private func exclusive<T>(_ body: () async throws -> T) async throws -> T {
        await mutex.lock()
        do {
            let r = try await body()
            await mutex.unlock()
            return r
        } catch {
            await mutex.unlock()
            throw error
        }
    }

    // MARK: Collegamento

    func connect() async throws {
        try await exclusive { try await open() }
    }

    private func open() async throws {
        control?.cancel()
        pending = Data()
        extendedPassive = true
        waitLock.withLock { refused = nil }
        let t = session.streamTask(withHostName: server.host, port: server.effectivePort)
        control = t
        t.resume()
        do {
            var hello = try await reply()
            while hello.code == 120 { hello = try await reply() }
            guard hello.code == 220 else { throw Self.error(hello) }
            if secure {
                let r = try await send("AUTH TLS", expecting: nil)
                guard r.code == 234 else { throw RemoteError.server("Il server non supporta FTP con TLS. Scegli «FTP» solo se ti fidi della rete.") }
                pending = Data()
                t.startSecureConnection()
            }
            let user = server.user.isEmpty ? "anonymous" : server.user
            var r = try await send("USER \(user)", expecting: nil)
            if r.code == 331 { r = try await send("PASS \(server.user.isEmpty && password.isEmpty ? "ospite@" : password)", expecting: nil) }
            guard (200...299).contains(r.code) else { throw Self.error(r) }
            if secure {
                try await send("PBSZ 0")
                try await send("PROT P")
            }
            let f = try await send("FEAT", expecting: nil)
            features = f.code == 211 ? Set(f.lines.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }) : []
            if server.encoding == .utf8 && features.contains("UTF8") { _ = try await send("OPTS UTF8 ON", expecting: nil) }
            try await send("TYPE I")
        } catch {
            t.cancel()
            control = nil
            throw error
        }
    }

    func disconnect() async {
        if let control { try? await write(control, Data("QUIT\r\n".utf8), timeout: 2) }
        control?.cancel()
        control = nil
        session.finishTasksAndInvalidate()
    }

    /// Apre il canale dei dati in modalità passiva. L'indirizzo è sempre quello del server: quello
    /// annunciato nella risposta può essere sbagliato (NAT) o puntare altrove.
    private func dataChannel() async throws -> DataChannel {
        var port: Int?
        if extendedPassive {
            let r = try await send("EPSV", expecting: nil)
            if r.code == 229 { port = Self.extendedPort(r.text) } else { extendedPassive = false }
        }
        if port == nil {
            extendedPassive = false
            port = Self.passivePort(try await send("PASV", expecting: 227...227).text)
        }
        guard let port else { throw RemoteError.server("Il server non accetta connessioni passive.") }
        let t = try DataChannel(host: server.host, port: port, secure: secure, allowsUntrusted: server.allowsUntrustedCertificate)
        t.start()
        return t
    }

    static func extendedPort(_ s: String) -> Int? {
        guard let r = s.range(of: #"\|(\d+)\|"#, options: .regularExpression) else { return nil }
        return Int(s[r].dropFirst().dropLast())
    }

    static func passivePort(_ s: String) -> Int? {
        guard let r = s.range(of: #"\d+(,\d+){5}"#, options: .regularExpression) else { return nil }
        let n = s[r].split(separator: ",").compactMap { Int($0) }
        return n.count == 6 && n[4] < 256 && n[5] < 256 ? n[4] * 256 + n[5] : nil
    }

    /// Esegue un comando che trasferisce dati.
    private func transfer(_ command: String, _ body: (DataChannel) async throws -> Void) async throws {
        let data = try await dataChannel()
        defer { data.cancel() }
        let start = try await send(command, expecting: nil)
        guard (100...199).contains(start.code) else { throw Self.error(start) }
        do {
            try await data.ready()
            try await body(data)
        } catch {
            // interrotto a metà: il canale di controllo non è più allineato, si riapre alla prossima operazione
            data.cancel()
            control?.cancel()
            control = nil
            throw error
        }
        let end = try await reply()
        guard (200...299).contains(end.code) else { throw Self.error(end) }
    }

    private func ensureOpen() async throws { if control == nil { try await open() } }

    // MARK: Operazioni

    func list(_ path: String) async throws -> [RemoteEntry] {
        try await exclusive {
            try await ensureOpen()
            try await send("CWD \(path)")
            var raw = Data()
            let machine = features.contains { $0.hasPrefix("MLST") || $0.hasPrefix("MLSD") }
            func receive(_ t: DataChannel) async throws {
                while true {
                    let (d, eof) = try await t.read(max: 1 << 16)
                    raw.append(d)
                    if eof || d.isEmpty { break }
                    guard raw.count < 64 << 20 else { throw RemoteError.server("Elenco troppo grande.") }
                }
            }
            try await transfer(machine ? "MLSD" : "LIST -a", receive)
            let lines = decode(raw).split(whereSeparator: \.isNewline).map(String.init)
            return lines.compactMap { machine ? Self.parseMachineLine($0, in: path) : Self.parseListLine($0, in: path) }
        }
    }

    func download(_ entry: RemoteEntry, to url: URL, progress: ArchiveProgress) async throws {
        try await exclusive {
            try await ensureOpen()
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let h = try FileHandle(forWritingTo: url)
            defer { try? h.close() }
            var got: Int64 = 0
            try await transfer("RETR \(entry.path)") { t in
                while true {
                    try progress.check()
                    let (d, eof) = try await t.read(max: 1 << 18)
                    try h.write(contentsOf: d)
                    got += Int64(d.count)
                    if entry.size > 0 { progress.update(Double(got) / Double(entry.size)) }
                    if eof || d.isEmpty { break }
                }
            }
            if entry.size > 0 && got < entry.size { throw RemoteError.server("Trasferimento incompleto: ricevuti \(got) byte su \(entry.size).") }
        }
    }

    func upload(_ url: URL, to path: String, progress: ArchiveProgress) async throws {
        try await exclusive {
            try await ensureOpen()
            let f = try RandomAccessFile(url: url)
            try await transfer("STOR \(path)") { t in
                var sent: UInt64 = 0
                while sent < f.size {
                    try progress.check()
                    let d = try f.read(at: sent, count: Int(min(1 << 18, f.size - sent)))
                    try await t.write(d)
                    sent += UInt64(d.count)
                    progress.update(Double(sent) / Double(f.size))
                }
                try await t.finish()
            }
            // un invio interrotto può sembrare concluso: dove il server lo permette si confronta la dimensione
            let r = try await send("SIZE \(path)", expecting: nil)
            if r.code == 213, let n = UInt64(r.text.trimmingCharacters(in: .whitespaces)), n != f.size {
                throw RemoteError.server("Invio incompleto: arrivati \(n) byte su \(f.size).")
            }
        }
    }

    func makeDirectory(_ path: String) async throws {
        try await exclusive { try await ensureOpen(); try await send("MKD \(path)") }
    }

    func remove(_ entry: RemoteEntry) async throws {
        try await exclusive {
            try await ensureOpen()
            try await send((entry.isDirectory && !entry.isSymlink ? "RMD " : "DELE ") + entry.path)
        }
    }

    func rename(_ path: String, to newPath: String) async throws {
        try await exclusive {
            try await ensureOpen()
            try await send("RNFR \(path)", expecting: 300...399)
            try await send("RNTO \(newPath)")
        }
    }

    // MARK: Elenchi

    /// Riga MLSD: "type=file;size=12;modify=20240102030405; nome".
    static func parseMachineLine(_ line: String, in dir: String) -> RemoteEntry? {
        guard let sp = line.firstIndex(of: " ") else { return nil }
        let name = String(line[line.index(after: sp)...])
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        var facts: [String: String] = [:]
        for f in line[..<sp].split(separator: ";") {
            if let eq = f.firstIndex(of: "=") { facts[f[..<eq].lowercased()] = String(f[f.index(after: eq)...]) }
        }
        let type = facts["type"]?.lowercased() ?? "file"
        if type == "cdir" || type == "pdir" { return nil }
        var e = RemoteEntry(path: RemotePath.join(dir, name), isDirectory: type == "dir")
        e.isSymlink = type.contains("symlink") || type.contains("slink")
        e.size = Int64(facts["size"] ?? "") ?? 0
        e.permissions = facts["unix.mode"].flatMap { UInt16($0, radix: 8) }.map { $0 & 0o7777 }
        if let m = facts["modify"] {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(identifier: "UTC")
            df.dateFormat = "yyyyMMddHHmmss"
            e.modified = df.date(from: String(m.prefix(14)))
        }
        return e
    }

    /// Riga di LIST in stile Unix o Windows.
    static func parseListLine(_ line: String, in dir: String, now: Date = Date()) -> RemoteEntry? {
        func groups(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
            return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: line).map { String(line[$0]) } ?? "" }
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "UTC")
        if let g = groups(#"^([bcdlps-])([rwxsStT-]{9})[+@.]?\s+\d+\s+\S+\s+(?:\S+\s+)?(\d+)\s+([A-Za-z]{3})\s+(\d{1,2})\s+(\d{4}|\d{1,2}:\d{2})\s(.+)$"#) {
            var name = g[6]
            let link = g[0] == "l"
            if link, let r = name.range(of: " -> ") { name = String(name[..<r.lowerBound]) }
            guard name != ".", name != ".." else { return nil }
            var e = RemoteEntry(path: RemotePath.join(dir, name), isDirectory: g[0] == "d")
            e.isSymlink = link
            e.size = Int64(g[2]) ?? 0
            var mode: UInt16 = 0
            for (i, c) in g[1].enumerated() where c != "-" && c != "S" && c != "T" { mode |= 1 << UInt16(8 - i) }
            e.permissions = mode
            if g[5].contains(":") {
                // senza anno: è l'ultima volta che quella data è passata
                let year = Calendar(identifier: .gregorian).component(.year, from: now)
                df.dateFormat = "MMM d yyyy HH:mm"
                e.modified = df.date(from: "\(g[3]) \(g[4]) \(year) \(g[5])")
                if let m = e.modified, m > now.addingTimeInterval(86_400) { e.modified = df.date(from: "\(g[3]) \(g[4]) \(year - 1) \(g[5])") }
            } else {
                df.dateFormat = "MMM d yyyy"
                e.modified = df.date(from: "\(g[3]) \(g[4]) \(g[5])")
            }
            return e
        }
        if let g = groups(#"^(\d{2}-\d{2}-(?:\d{4}|\d{2}))\s+(\d{2}:\d{2}\s*[AaPp][Mm])\s+(<DIR>|\d+)\s+(.+)$"#) {
            guard g[3] != ".", g[3] != ".." else { return nil }
            var e = RemoteEntry(path: RemotePath.join(dir, g[3]), isDirectory: g[2] == "<DIR>")
            e.size = Int64(g[2]) ?? 0
            df.dateFormat = g[0].count == 10 ? "MM-dd-yyyy hh:mma" : "MM-dd-yy hh:mma"
            e.modified = df.date(from: g[0] + " " + g[1].uppercased().replacingOccurrences(of: " ", with: ""))
            return e
        }
        return nil
    }
}
