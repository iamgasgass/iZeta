import Foundation

/// Client WebDAV (Nextcloud, NAS, Apache, IIS, un altro iPhone con iZeta…).
final class WebDAVClient: RemoteFileSystem {
    private let server: RemoteServer
    private let base: URL
    private let session: URLSession

    init(server: RemoteServer, password: String) throws {
        self.server = server
        var c = URLComponents()
        c.scheme = server.kind == .webdavs ? "https" : "http"
        c.host = server.host
        if server.effectivePort != server.kind.defaultPort { c.port = server.effectivePort }
        c.path = "/"
        guard let u = c.url else { throw RemoteError.server("Indirizzo del server non valido.") }
        base = u
        let credential = server.user.isEmpty ? nil : URLCredential(user: server.user, password: password, persistence: .forSession)
        let conf = URLSessionConfiguration.ephemeral
        conf.timeoutIntervalForRequest = 60
        session = URLSession(configuration: conf, delegate: RemoteSessionDelegate(host: server.host, allowsUntrusted: server.allowsUntrustedCertificate,
                                                                                  credential: credential), delegateQueue: nil)
    }

    private func url(_ path: String, directory: Bool = false) throws -> URL {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)
        c?.path = path + (directory && !path.hasSuffix("/") ? "/" : "")
        guard let u = c?.url else { throw RemoteError.server("Percorso non valido.") }
        return u
    }

    private func request(_ method: String, _ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = method
        return r
    }

    private func check(_ response: URLResponse?, allowing extra: Set<Int> = []) throws {
        guard let http = response as? HTTPURLResponse else { throw RemoteError.server("Risposta del server non valida.") }
        if (200...299).contains(http.statusCode) || extra.contains(http.statusCode) { return }
        switch http.statusCode {
        case 401: throw RemoteError.authentication
        case 403: throw RemoteError.server("Il server non permette questa operazione.")
        case 404: throw RemoteError.server("L'elemento non esiste più sul server.")
        case 405: throw RemoteError.server("Operazione non prevista: l'elemento esiste già o il server non è WebDAV.")
        case 507: throw RemoteError.server("Spazio esaurito sul server.")
        default: throw RemoteError.server("Il server ha risposto con l'errore \(http.statusCode).")
        }
    }

    func connect() async throws { _ = try await propfind(RemotePath.normalize(server.path), depth: "0") }
    func disconnect() async { session.finishTasksAndInvalidate() }

    private func propfind(_ path: String, depth: String) async throws -> [RemoteEntry] {
        var r = request("PROPFIND", try url(path, directory: true))
        r.setValue(depth, forHTTPHeaderField: "Depth")
        r.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?><D:propfind xmlns:D="DAV:"><D:prop><D:resourcetype/><D:getcontentlength/><D:getlastmodified/></D:prop></D:propfind>
        """.utf8)
        let (d, resp) = try await session.data(for: r)
        try check(resp)
        guard (resp as? HTTPURLResponse)?.statusCode == 207 else { throw RemoteError.server("A questo indirizzo non risponde un server WebDAV.") }
        return try DAVListParser.parse(d)
    }

    func list(_ path: String) async throws -> [RemoteEntry] {
        let own = RemotePath.normalize(path)
        // il server elenca anche la cartella stessa
        return try await propfind(own, depth: "1").filter {
            $0.path.precomposedStringWithCanonicalMapping != own.precomposedStringWithCanonicalMapping
        }
    }

    /// Avvia un'attività con avanzamento e annullamento.
    private func run<T>(_ progress: ArchiveProgress, _ make: (@escaping (T?, URLResponse?, Error?) -> Void) -> URLSessionTask) async throws -> (T, URLResponse) {
        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        return try await withCheckedThrowingContinuation { cont in
            let task = make { value, response, error in
                if let value, let response, error == nil { cont.resume(returning: (value, response)) }
                else { cont.resume(throwing: progress.isCancelled ? ArchiveError.cancelled : (error ?? RemoteError.notConnected)) }
            }
            observation = task.progress.observe(\.fractionCompleted) { [weak task] p, _ in
                progress.update(p.fractionCompleted)
                if progress.isCancelled { task?.cancel() }
            }
            task.resume()
        }
    }

    func download(_ entry: RemoteEntry, to url: URL, progress: ArchiveProgress) async throws {
        let req = request("GET", try self.url(entry.path))
        let session = self.session
        let holding = url.deletingLastPathComponent().appendingPathComponent(".izeta-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: holding) }
        let (_, resp): (Bool, URLResponse) = try await run(progress) { done in
            session.downloadTask(with: req) { temp, response, error in
                // il file temporaneo sparisce al ritorno da questa funzione
                guard let temp else { return done(nil, response, error) }
                do {
                    try FileManager.default.moveItem(at: temp, to: holding)
                    done(true, response, error)
                } catch { done(nil, response, error) }
            }
        }
        try check(resp)
        try FileManager.default.moveItem(at: holding, to: url)
    }

    func upload(_ url: URL, to path: String, progress: ArchiveProgress) async throws {
        let req = request("PUT", try self.url(path))
        let session = self.session
        let (_, resp): (Data, URLResponse) = try await run(progress) { done in
            session.uploadTask(with: req, fromFile: url) { d, r, e in done(d ?? (e == nil ? Data() : nil), r, e) }
        }
        try check(resp)
    }

    func makeDirectory(_ path: String) async throws {
        let (_, r) = try await session.data(for: request("MKCOL", try url(path, directory: true)))
        try check(r)
    }

    func remove(_ entry: RemoteEntry) async throws {
        let (_, r) = try await session.data(for: request("DELETE", try url(entry.path, directory: entry.isDirectory)))
        // l'elemento può essere già sparito insieme alla sua cartella
        try check(r, allowing: [404])
    }

    func rename(_ path: String, to newPath: String) async throws {
        var r = request("MOVE", try url(path))
        r.setValue(try url(newPath).absoluteString, forHTTPHeaderField: "Destination")
        r.setValue("F", forHTTPHeaderField: "Overwrite")
        let (_, resp) = try await session.data(for: r)
        if (resp as? HTTPURLResponse)?.statusCode == 412 { throw RemoteError.server("Esiste già un elemento con questo nome.") }
        try check(resp)
    }
}

/// Legge la risposta "multistatus" di PROPFIND.
final class DAVListParser: NSObject, XMLParserDelegate {
    private var entries: [RemoteEntry] = []
    private var text = ""
    private var href = ""
    private var size: Int64 = 0
    private var modified: Date?
    private var isCollection = false

    static func parse(_ data: Data) throws -> [RemoteEntry] {
        let d = DAVListParser()
        let p = XMLParser(data: data)
        p.shouldProcessNamespaces = true
        p.delegate = d
        guard p.parse() else { throw RemoteError.server("Elenco del server non leggibile.") }
        return d.entries
    }

    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if name == "response" { href = ""; size = 0; modified = nil; isCollection = false }
        if name == "collection" { isCollection = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "href": if href.isEmpty { href = value }
        case "getcontentlength": size = Int64(value) ?? 0
        case "getlastmodified": modified = Self.httpDate.date(from: value)
        case "response":
            // l'indirizzo può essere completo o solo il percorso, sempre codificato
            let encoded = URLComponents(string: href)?.percentEncodedPath ?? href
            guard let path = encoded.removingPercentEncoding, !path.isEmpty else { return }
            var e = RemoteEntry(path: RemotePath.normalize(path), isDirectory: isCollection)
            e.size = isCollection ? 0 : size
            e.modified = modified
            entries.append(e)
        default: break
        }
        text = ""
    }
}
