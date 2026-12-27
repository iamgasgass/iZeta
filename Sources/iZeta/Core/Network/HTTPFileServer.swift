import Foundation
import Network
import CryptoKit
import UniformTypeIdentifiers

/// Server HTTP e WebDAV per una cartella: pagina per il browser, e disco di rete per Finder, Windows, Linux e app.
final class HTTPFileServer {
    struct Configuration {
        var root: URL
        var port: UInt16 = 8080
        /// Vuoti = nessun accesso richiesto.
        var user = ""
        var password = ""
        var readOnly = false
        /// Dove finiscono gli elementi eliminati; nil = eliminazione definitiva.
        var trash: ((URL) throws -> Void)?
    }

    let configuration: Configuration
    /// Messaggio per il registro; vero se la cartella è cambiata.
    var onEvent: ((String, Bool) -> Void)?
    /// Nil quando il server è pronto, altrimenti l'errore che lo ha fermato.
    var onState: ((String?) -> Void)?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "izeta.http")

    init(_ configuration: Configuration) { self.configuration = configuration }

    /// Porta effettiva (utile quando si chiede la 0).
    var port: UInt16? { listener?.port?.rawValue }

    func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        // mai raggiungibile dalla rete cellulare
        params.prohibitedInterfaceTypes = [.cellular]
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: configuration.port) ?? .any)
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return c.cancel() }
            HTTPConnection(c, server: self).start()
        }
        l.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.onState?(nil)
            case .failed(let e): self?.onState?(e.localizedDescription)
            default: break
            }
        }
        listener = l
        l.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    fileprivate func note(_ s: String, changed: Bool = false) { onEvent?(s, changed) }

    var requiresLogin: Bool { !configuration.password.isEmpty }

    /// Confronto a tempo costante, per non rivelare quanti caratteri sono giusti.
    fileprivate func accepts(_ header: String?) -> Bool {
        guard requiresLogin else { return true }
        guard let header, header.lowercased().hasPrefix("basic "),
              let d = Data(base64Encoded: header.dropFirst(6).trimmingCharacters(in: .whitespaces)) else { return false }
        // alcuni programmi inviano le lettere accentate scomposte, altri in Latin-1
        guard let sent = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) else { return false }
        func digest(_ s: String) -> SHA256.Digest { SHA256.hash(data: Data(s.precomposedStringWithCanonicalMapping.utf8)) }
        return digest(sent) == digest("\(configuration.user):\(configuration.password)")
    }
}

/// Scompone il corpo "chunked" di una richiesta (usato dal Finder per scrivere i file).
struct ChunkedDecoder {
    private enum State { case size, data(Int), afterData, trailer }
    private var state = State.size
    private var line: [UInt8] = []
    private(set) var isFinished = false

    mutating func feed(_ input: Data, sink: (Data) throws -> Void) throws {
        var d = input[...]
        while !d.isEmpty, !isFinished {
            if case .data(let left) = state {
                let part = d.prefix(left)
                try sink(Data(part))
                d = d.dropFirst(part.count)
                state = left == part.count ? .afterData : .data(left - part.count)
                continue
            }
            let b = d.removeFirst()
            guard b == 0x0A else {
                line.append(b)
                if line.count > 8192 { throw ArchiveError.corrupted("richiesta HTTP non valida") }
                continue
            }
            let s = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            line = []
            switch state {
            case .size:
                guard let n = Int(s.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces), radix: 16), n >= 0 else {
                    throw ArchiveError.corrupted("richiesta HTTP non valida")
                }
                state = n == 0 ? .trailer : .data(n)
            case .afterData: state = .size
            case .trailer: if s.isEmpty { isFinished = true }
            case .data: break
            }
        }
    }
}

/// Una connessione HTTP/1.1 (una richiesta per connessione).
private final class HTTPConnection {
    private let connection: NWConnection
    private let server: HTTPFileServer
    private let queue = DispatchQueue(label: "izeta.http.connection")
    private var buffer = Data()
    private var method = ""
    private var target = ""
    private var headers: [String: String] = [:]
    private var headerDone = false

    init(_ connection: NWConnection, server: HTTPFileServer) {
        self.connection = connection
        self.server = server
    }

    private var root: URL { server.configuration.root }
    private var readOnly: Bool { server.configuration.readOnly }
    private let fm = FileManager.default

    func start() {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 30) { [weak self] in
            if let self, !self.headerDone { self.connection.cancel() }
        }
        receiveHeader()
    }

    private func receiveHeader() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, done, err in
            if let data { buffer.append(data) }
            if let r = buffer.range(of: Data("\r\n\r\n".utf8)) {
                headerDone = true
                let head = String(decoding: buffer[buffer.startIndex..<r.lowerBound], as: UTF8.self)
                buffer = Data(buffer[r.upperBound...])
                parse(head)
                route()
            } else if done || err != nil || buffer.count > 256 * 1024 {
                headerDone = true
                connection.cancel()
            } else {
                receiveHeader()
            }
        }
    }

    private func parse(_ head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        method = parts.count > 0 ? String(parts[0]) : ""
        target = parts.count > 1 ? String(parts[1]) : "/"
        for l in lines.dropFirst() {
            if let c = l.firstIndex(of: ":") {
                headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
            }
        }
    }

    // MARK: Percorsi

    private var components: URLComponents? { URLComponents(string: target.hasPrefix("/") ? "http://izeta" + target : target) }
    private var requestPath: String { components?.path ?? "/" }

    private func query() -> [String: String] {
        var q: [String: String] = [:]
        for i in components?.queryItems ?? [] { q[i.name] = i.value ?? "" }
        return q
    }

    /// File indicato dalla richiesta, sempre dentro la cartella condivisa.
    private func file(_ rel: String?) -> URL? {
        var u = root
        // niente conversione di "\\" in "/": sarebbe un nome diverso da quello chiesto
        for c in (rel ?? "").split(separator: "/", omittingEmptySubsequences: true) where c != "." {
            if c == ".." || c.contains("\0") { return nil }
            u.appendPathComponent(String(c))
        }
        return CanonicalPath.relative(u, to: root) != nil ? u : nil
    }

    private func relative(_ u: URL) -> String { CanonicalPath.relative(u, to: root) ?? "" }
    private func isRoot(_ u: URL) -> Bool { relative(u).isEmpty }
    private func isDirectory(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    private func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }

    // MARK: Risposte

    /// Invia la risposta e chiude, lasciando al client il tempo di leggerla.
    private func send(_ status: String, type: String = "text/plain; charset=utf-8", body: Data = Data(), extra: [String] = []) {
        var head = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: same-origin\r\n"
        if !body.isEmpty { head += "Content-Type: \(type)\r\n" }
        for e in extra { head += e + "\r\n" }
        head += "\r\n"
        connection.send(content: Data(head.utf8) + (method == "HEAD" ? Data() : body), contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [self] _ in linger() })
    }

    /// Dopo l'ultima scrittura legge ed elimina ciò che il client sta ancora inviando: chiudere subito gli toglierebbe la risposta.
    private func linger() {
        queue.asyncAfter(deadline: .now() + 5) { [connection] in connection.cancel() }
        func drain() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [connection] _, _, done, err in
                if done || err != nil { connection.cancel() } else { drain() }
            }
        }
        drain()
    }

    private func fail(_ status: String) { send(status, body: Data(status.utf8)) }

    /// Traduce un errore del file system.
    private func fail(_ error: Error) {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError { fail("507 Insufficient Storage") }
        else { fail("500 Internal Server Error") }
    }

    // MARK: Corpo della richiesta

    /// Legge tutto il corpo, a lunghezza nota o "chunked".
    private func readBody(sink: @escaping (Data) throws -> Void, completion: @escaping (Error?) -> Void) {
        if headers["expect"]?.lowercased() == "100-continue" {
            connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
        }
        let chunked = headers["transfer-encoding"]?.lowercased().contains("chunked") == true
        var decoder = ChunkedDecoder()
        var remaining = Int64(headers["content-length"] ?? "0") ?? 0

        func consume(_ d: Data) throws -> Bool {
            if chunked {
                try decoder.feed(d, sink: sink)
                return decoder.isFinished
            }
            let part = d.prefix(Int(min(Int64(d.count), max(0, remaining))))
            if !part.isEmpty { try sink(Data(part)) }
            remaining -= Int64(part.count)
            return remaining <= 0
        }
        func pump() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, err in
                do {
                    if let data, try consume(data) { return completion(nil) }
                    if let err { return completion(err) }
                    if done { return completion(ArchiveError.io("richiesta interrotta")) }
                    pump()
                } catch { completion(error) }
            }
        }
        do {
            let first = buffer
            buffer = Data()
            if try consume(first) { completion(nil) } else { pump() }
        } catch { completion(error) }
    }

    private func smallBody(_ then: @escaping (Data) -> Void) {
        var d = Data()
        readBody(sink: { part in
            d.append(part)
            if d.count > 1 << 20 { throw ArchiveError.io("richiesta troppo grande") }
        }, completion: { [self] error in
            if error != nil { fail("400 Bad Request") } else { then(d) }
        })
    }

    // MARK: Smistamento

    private static let writing: Set<String> = ["PUT", "DELETE", "MKCOL", "COPY", "MOVE", "PROPPATCH", "LOCK", "UNLOCK", "POST"]

    private func route() {
        guard server.accepts(headers["authorization"]) else {
            if headers["authorization"] != nil { server.note("Accesso rifiutato") }
            // chi prova molte password deve aspettare ogni volta
            queue.asyncAfter(deadline: .now() + (headers["authorization"] == nil ? 0 : 1)) { [self] in
                send("401 Unauthorized", body: Data("Accesso richiesto".utf8), extra: ["WWW-Authenticate: Basic realm=\"iZeta\", charset=\"UTF-8\""])
            }
            return
        }
        if method == "POST", let origin = headers["origin"] {
            // un altro sito aperto nello stesso browser non deve poter inviare comandi
            let from = URLComponents(string: origin)
            let host = (from?.host ?? "") + (from?.port.map { ":\($0)" } ?? "")
            if host.lowercased() != (headers["host"] ?? "").lowercased() { return fail("403 Forbidden") }
        }
        if readOnly && Self.writing.contains(method) { return fail("403 Forbidden") }
        let q = query()
        switch method {
        case "OPTIONS":
            send("200 OK", extra: ["DAV: 1, 2", "MS-Author-Via: DAV",
                                   "Allow: OPTIONS, GET, HEAD, PROPFIND" + (readOnly ? "" : ", PUT, DELETE, MKCOL, COPY, MOVE, LOCK, UNLOCK, PROPPATCH")])
        case "GET", "HEAD":
            if requestPath == "/" { sendIndex(q["path"]) }
            else if requestPath == "/download", let p = q["path"] { sendFile(file(p), attachment: true) }
            else { sendFile(file(requestPath), attachment: false) }
        case "POST": post(q)
        case "PROPFIND": smallBody { [self] _ in propfind() }
        case "PROPPATCH": smallBody { [self] _ in proppatch() }
        case "MKCOL": makeCollection()
        case "PUT": put()
        case "DELETE": delete()
        case "COPY", "MOVE": copyOrMove()
        case "LOCK": smallBody { [self] _ in lock() }
        case "UNLOCK": send("204 No Content")
        default: fail("405 Method Not Allowed")
        }
    }

    // MARK: Pagina per il browser

    private func post(_ q: [String: String]) {
        switch requestPath {
        case "/upload":
            guard let dir = file(q["path"]), isDirectory(dir), let raw = q["name"] else { return fail("400 Bad Request") }
            let name = raw.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? ""
            guard !name.isEmpty, name != "..", name != "." else { return fail("400 Bad Request") }
            receiveFile(in: dir, name: name) { [self] temp in
                let dst = FileOps.uniqueURL(dir.appendingPathComponent(name))
                try fm.moveItem(at: temp, to: dst)
                server.note("Ricevuto \(dst.lastPathComponent)", changed: true)
                send("200 OK", body: Data("OK".utf8))
            }
        case "/mkdir":
            if let dir = file(q["path"]), let name = q["name"], !name.isEmpty, name != ".", name != ".." {
                try? fm.createDirectory(at: FileOps.uniqueURL(dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))),
                                        withIntermediateDirectories: true)
                server.note("Creata cartella \(name)", changed: true)
            }
            redirect(q["path"] ?? "")
        case "/delete":
            var parent = ""
            if let u = file(q["path"]), !isRoot(u) {
                parent = relative(u.deletingLastPathComponent())
                try? remove(u)
                server.note("Eliminato \(u.lastPathComponent)", changed: true)
            }
            redirect(parent)
        default: fail("404 Not Found")
        }
    }

    private func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? "" }
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private func redirect(_ rel: String) { send("303 See Other", extra: ["Location: /?path=\(encode(rel))"]) }

    private func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private struct Item { let url: URL; let isDirectory: Bool; let size: Int64; let modified: Date; let created: Date }

    private func item(_ u: URL) -> Item {
        let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .creationDateKey])
        return Item(url: u, isDirectory: v?.isDirectory == true, size: Int64(v?.fileSize ?? 0),
                    modified: v?.contentModificationDate ?? Date(timeIntervalSince1970: 0), created: v?.creationDate ?? Date(timeIntervalSince1970: 0))
    }

    private func items(in dir: URL) -> [Item] {
        ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                                      options: [.skipsHiddenFiles])) ?? [])
            .map(item)
            .sorted { a, b in a.isDirectory != b.isDirectory ? a.isDirectory
                : a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending }
    }

    private func sendIndex(_ rel: String?) {
        guard let dir = file(rel), isDirectory(dir) else { return fail("404 Not Found") }
        let relPath = relative(dir)
        var rows = ""
        if !relPath.isEmpty {
            let up = (relPath as NSString).deletingLastPathComponent
            rows += "<tr><td colspan=3><a href=\"/?path=\(encode(up))\">⬆︎ Cartella superiore</a></td></tr>"
        }
        for it in items(in: dir) {
            let r = relPath.isEmpty ? it.url.lastPathComponent : relPath + "/" + it.url.lastPathComponent
            let link = it.isDirectory ? "/?path=\(encode(r))" : "/download?path=\(encode(r))"
            let dl = it.isDirectory ? "<a href=\"/download?path=\(encode(r))\">ZIP</a>" : "<a href=\"\(link)\" download>Scarica</a>"
            let del = readOnly ? "" : " <form method=post action=\"/delete?path=\(encode(r))\" onsubmit=\"return confirm('Eliminare?')\"><button>Elimina</button></form>"
            rows += """
            <tr><td>\(it.isDirectory ? "📁" : "📄") <a href="\(link)">\(esc(it.url.lastPathComponent))</a></td>
            <td>\(it.isDirectory ? "—" : ByteCountFormatter.string(fromByteCount: it.size, countStyle: .file))</td>
            <td>\(dl)\(del)</td></tr>
            """
        }
        // "</script>" in un nome di cartella non deve chiudere lo script
        let json = String(decoding: (try? JSONSerialization.data(withJSONObject: [relPath])) ?? Data("[\"\"]".utf8), as: UTF8.self)
            .replacingOccurrences(of: "<", with: "\\u003c")
        let tools = readOnly ? "" : """
        <div class=card><div id=drop>Trascina qui i file oppure <input type=file id=f multiple></div><progress id=p value=0 max=1 hidden></progress>
        <form method=post action="/mkdir?path=\(encode(relPath))" onsubmit="this.action+='&name='+encodeURIComponent(this.n.value)">
        <p><input name=n placeholder="Nuova cartella"> <input type=submit value=Crea></p></form></div>
        """
        let script = readOnly ? "" : """
        <script>
        const path=\(json)[0];
        async function up(files){const p=document.getElementById('p');p.hidden=false;let i=0;
        for(const f of files){p.value=i/files.length;await fetch('/upload?path='+encodeURIComponent(path)+'&name='+encodeURIComponent(f.name),{method:'POST',body:f});i++}
        location.reload()}
        document.getElementById('f').onchange=e=>up([...e.target.files]);
        const d=document.getElementById('drop');d.ondragover=e=>{e.preventDefault()};d.ondrop=e=>{e.preventDefault();up([...e.dataTransfer.files])};
        </script>
        """
        let html = """
        <!doctype html><html lang=it><head><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1">
        <title>iZeta – \(esc(relPath.isEmpty ? "Libreria" : relPath))</title>
        <style>
        body{font:15px -apple-system,system-ui,sans-serif;margin:0;background:linear-gradient(135deg,#0b1020,#1b1340);color:#eef;min-height:100vh}
        main{max-width:960px;margin:auto;padding:28px}
        .card{background:rgba(255,255,255,.07);border:1px solid rgba(255,255,255,.14);border-radius:22px;padding:18px;margin-bottom:18px;backdrop-filter:blur(20px)}
        h1{font-size:26px;margin:0 0 4px} a{color:#9cc3ff;text-decoration:none} table{width:100%;border-collapse:collapse}
        td{padding:9px 6px;border-bottom:1px solid rgba(255,255,255,.08)} form{display:inline}
        button,input[type=submit]{background:rgba(255,255,255,.12);color:#fff;border:1px solid rgba(255,255,255,.2);border-radius:99px;padding:6px 14px;cursor:pointer}
        #drop{border:2px dashed rgba(255,255,255,.3);border-radius:18px;padding:26px;text-align:center}
        progress{width:100%}
        </style></head><body><main>
        <div class=card><h1>iZeta</h1><div>/\(esc(relPath))\(readOnly ? " · sola lettura" : "")</div></div>
        \(tools)
        <div class=card><table>\(rows.isEmpty ? "<tr><td>Cartella vuota</td></tr>" : rows)</table></div>
        \(script)</main></body></html>
        """
        send("200 OK", type: "text/html; charset=utf-8", body: Data(html.utf8))
    }

    // MARK: Invio dei file

    private func etag(_ i: Item) -> String { "\"\(String(i.size, radix: 16))-\(String(Int64(i.modified.timeIntervalSince1970 * 1000), radix: 16))\"" }

    private func mime(_ u: URL) -> String { UTType(filenameExtension: u.pathExtension)?.preferredMIMEType ?? "application/octet-stream" }

    private func sendFile(_ source: URL?, attachment: Bool) {
        guard var u = source, exists(u) else { return fail("404 Not Found") }
        var temp: URL?
        if isDirectory(u) {
            // una cartella si scarica come ZIP, ma solo dalla pagina del browser
            guard attachment else { return redirect(relative(u)) }
            let folder = Workspace.temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let z = folder.appendingPathComponent((isRoot(u) ? "iZeta" : u.lastPathComponent) + ".zip")
            let sources = isRoot(u) ? items(in: u).map(\.url) : [u]
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try ArchiveCreator.create(from: sources, to: z, options: CreateOptions(), progress: ArchiveProgress())
            } catch {
                try? fm.removeItem(at: folder)
                return fail(error)
            }
            u = z
            temp = folder
        }
        let info = item(u)
        guard let f = try? RandomAccessFile(url: u) else { return fail("404 Not Found") }
        var offset: UInt64 = 0
        var end = f.size
        var status = "200 OK"
        var extra = ["Accept-Ranges: bytes", "ETag: \(etag(info))", "Last-Modified: \(Self.httpDate.string(from: info.modified))"]
        if temp == nil, let range = headers["range"], f.size > 0, headers["if-range"].map({ $0 == etag(info) }) ?? true {
            guard let r = Self.parseRange(range, size: f.size) else {
                return send("416 Range Not Satisfiable", extra: ["Content-Range: bytes */\(f.size)"])
            }
            offset = r.lowerBound
            end = r.upperBound
            status = "206 Partial Content"
            extra.append("Content-Range: bytes \(offset)-\(end - 1)/\(f.size)")
        }
        // una pagina HTML della libreria aperta nel browser non deve poter usare la sessione di iZeta
        if attachment { extra.append("Content-Disposition: attachment; filename*=UTF-8''\(encode(u.lastPathComponent))") }
        else { extra.append("Content-Security-Policy: sandbox") }
        var head = "HTTP/1.1 \(status)\r\nContent-Type: \(attachment ? "application/octet-stream" : mime(u))\r\nContent-Length: \(end - offset)\r\nConnection: close\r\nX-Content-Type-Options: nosniff\r\n"
        for e in extra { head += e + "\r\n" }
        head += "\r\n"
        if method == "HEAD" {
            if let temp { try? fm.removeItem(at: temp) }
            return connection.send(content: Data(head.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [self] _ in linger() })
        }
        if attachment { server.note("Scaricato \(u.lastPathComponent)") }
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        func next() {
            guard offset < end else {
                connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [self] _ in linger() })
                if let temp { try? fm.removeItem(at: temp) }
                return
            }
            guard let d = try? f.read(at: offset, count: Int(min(1 << 20, end - offset))) else {
                // meglio interrompere che consegnare un file incompleto come se fosse intero
                connection.cancel()
                if let temp { try? fm.removeItem(at: temp) }
                return
            }
            offset += UInt64(d.count)
            connection.send(content: d, completion: .contentProcessed { [self] err in
                if err == nil { next() } else {
                    connection.cancel()
                    if let temp { try? fm.removeItem(at: temp) }
                }
            })
        }
        next()
    }

    /// Un solo intervallo: "bytes=0-99", "bytes=100-", "bytes=-50".
    static func parseRange(_ s: String, size: UInt64) -> Range<UInt64>? {
        guard s.lowercased().hasPrefix("bytes=") else { return nil }
        let p = s.dropFirst(6).split(separator: ",").first?.split(separator: "-", omittingEmptySubsequences: false) ?? []
        guard p.count == 2 else { return nil }
        let a = UInt64(p[0].trimmingCharacters(in: .whitespaces)), b = UInt64(p[1].trimmingCharacters(in: .whitespaces))
        if let a {
            guard a < size else { return nil }
            let last = min(b ?? (size - 1), size - 1)
            return last >= a ? a..<(last + 1) : nil
        }
        guard let b, b > 0 else { return nil }
        return (size - min(b, size))..<size
    }

    // MARK: Ricezione dei file

    /// Riceve il corpo in un file provvisorio; `done` lo mette al suo posto solo se è arrivato tutto.
    private func receiveFile(in dir: URL, name: String, done: @escaping (URL) throws -> Void) {
        let temp = dir.appendingPathComponent(".izeta-\(UUID().uuidString)")
        fm.createFile(atPath: temp.path, contents: nil)
        guard let h = try? FileHandle(forWritingTo: temp) else { return fail("409 Conflict") }
        readBody(sink: { try h.write(contentsOf: $0) }, completion: { [self] error in
            try? h.close()
            do {
                if let error { throw error }
                try done(temp)
            } catch {
                try? fm.removeItem(at: temp)
                fail(error)
            }
        })
    }

    private func remove(_ u: URL) throws {
        // i file di servizio di macOS non riempiono il Cestino
        if let trash = server.configuration.trash, !ArchiveCreator.isSystemJunk(u.lastPathComponent) { try trash(u) } else { try fm.removeItem(at: u) }
    }

    // MARK: WebDAV

    private static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f
    }()

    private func href(_ rel: String, isDirectory: Bool) -> String {
        "/" + rel.split(separator: "/").map { encode(String($0)) }.joined(separator: "/") + (isDirectory && !rel.isEmpty ? "/" : "")
    }

    private func response(_ i: Item, rel: String) -> String {
        var p = "<D:displayname>\(esc(rel.isEmpty ? "iZeta" : i.url.lastPathComponent))</D:displayname>"
            + "<D:getlastmodified>\(Self.httpDate.string(from: i.modified))</D:getlastmodified>"
            + "<D:creationdate>\(ISO8601DateFormatter().string(from: i.created))</D:creationdate>"
            + "<D:supportedlock><D:lockentry><D:lockscope><D:exclusive/></D:lockscope><D:locktype><D:write/></D:locktype></D:lockentry></D:supportedlock>"
        if i.isDirectory {
            p += "<D:resourcetype><D:collection/></D:resourcetype>"
            if let v = try? i.url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey]),
               let free = v.volumeAvailableCapacity, let total = v.volumeTotalCapacity {
                p += "<D:quota-available-bytes>\(free)</D:quota-available-bytes><D:quota-used-bytes>\(max(0, total - free))</D:quota-used-bytes>"
            }
        } else {
            p += "<D:resourcetype/><D:getcontentlength>\(i.size)</D:getcontentlength><D:getcontenttype>\(mime(i.url))</D:getcontenttype><D:getetag>\(esc(etag(i)))</D:getetag>"
        }
        return "<D:response><D:href>\(href(rel, isDirectory: i.isDirectory))</D:href><D:propstat><D:prop>\(p)</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
    }

    private func multistatus(_ body: String) {
        send("207 Multi-Status", type: "application/xml; charset=utf-8",
             body: Data("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<D:multistatus xmlns:D=\"DAV:\">\(body)</D:multistatus>".utf8))
    }

    private func propfind() {
        guard let u = file(requestPath), exists(u) else { return fail("404 Not Found") }
        let rel = requestPath.split(separator: "/").joined(separator: "/")
        let own = item(u)
        var out = response(own, rel: rel)
        if own.isDirectory && headers["depth"] != "0" {
            for i in items(in: u) { out += response(i, rel: (rel.isEmpty ? "" : rel + "/") + i.url.lastPathComponent) }
        }
        multistatus(out)
    }

    /// Windows e Finder impostano date e attributi dopo ogni copia: si conferma senza applicarli.
    private func proppatch() {
        guard let u = file(requestPath), exists(u) else { return fail("404 Not Found") }
        let rel = requestPath.split(separator: "/").joined(separator: "/")
        multistatus("<D:response><D:href>\(href(rel, isDirectory: isDirectory(u)))</D:href><D:propstat><D:prop/><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>")
    }

    private func makeCollection() {
        guard let u = file(requestPath), !isRoot(u) else { return fail("403 Forbidden") }
        if exists(u) { return fail("405 Method Not Allowed") }
        guard isDirectory(u.deletingLastPathComponent()) else { return fail("409 Conflict") }
        do {
            try fm.createDirectory(at: u, withIntermediateDirectories: false)
            server.note("Creata cartella \(u.lastPathComponent)", changed: true)
            send("201 Created")
        } catch { fail(error) }
    }

    private func put() {
        guard let u = file(requestPath), !isRoot(u) else { return fail("403 Forbidden") }
        if isDirectory(u) { return fail("405 Method Not Allowed") }
        let dir = u.deletingLastPathComponent()
        guard isDirectory(dir) else { return fail("409 Conflict") }
        receiveFile(in: dir, name: u.lastPathComponent) { [self] temp in
            let existed = exists(u)
            if existed { _ = try fm.replaceItemAt(u, withItemAt: temp) } else { try fm.moveItem(at: temp, to: u) }
            if !ArchiveCreator.isSystemJunk(u.lastPathComponent) { server.note("Ricevuto \(u.lastPathComponent)", changed: true) }
            send(existed ? "204 No Content" : "201 Created")
        }
    }

    private func delete() {
        guard let u = file(requestPath), !isRoot(u) else { return fail("403 Forbidden") }
        guard exists(u) else { return fail("404 Not Found") }
        do {
            try remove(u)
            server.note("Eliminato \(u.lastPathComponent)", changed: true)
            send("204 No Content")
        } catch { fail(error) }
    }

    private func copyOrMove() {
        guard let src = file(requestPath), !isRoot(src) else { return fail("403 Forbidden") }
        guard exists(src) else { return fail("404 Not Found") }
        guard let raw = headers["destination"], let path = URLComponents(string: raw)?.path, let dst = file(path), !isRoot(dst) else {
            return fail("400 Bad Request")
        }
        guard isDirectory(dst.deletingLastPathComponent()) else { return fail("409 Conflict") }
        // stesso file con maiuscole diverse: è una rinomina, non una sovrascrittura
        let sameFile = CanonicalPath.of(src).lowercased() == CanonicalPath.of(dst).lowercased()
        if CanonicalPath.of(src) == CanonicalPath.of(dst) { return fail("403 Forbidden") }
        if isDirectory(src) && CanonicalPath.relative(dst, to: src) != nil { return fail("403 Forbidden") }
        let existed = exists(dst) && !sameFile
        if existed && headers["overwrite"]?.uppercased() == "F" { return fail("412 Precondition Failed") }
        // non si può sostituire una cartella con qualcosa che contiene
        if existed && CanonicalPath.relative(src, to: dst) != nil { return fail("409 Conflict") }
        do {
            if existed { try remove(dst) }
            if method == "MOVE" { try fm.moveItem(at: src, to: dst) } else { try fm.copyItem(at: src, to: dst) }
            server.note("\(method == "MOVE" ? "Spostato" : "Copiato") \(dst.lastPathComponent)", changed: true)
            send(existed ? "204 No Content" : "201 Created")
        } catch { fail(error) }
    }

    /// Blocco solo formale: il Finder rifiuta di scrivere su server che non lo offrono.
    private func lock() {
        guard let u = file(requestPath) else { return fail("403 Forbidden") }
        var created = false
        if !exists(u) {
            guard isDirectory(u.deletingLastPathComponent()), fm.createFile(atPath: u.path, contents: nil) else { return fail("409 Conflict") }
            created = true
        }
        let token = "opaquelocktoken:" + UUID().uuidString.lowercased()
        let xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<D:prop xmlns:D=\"DAV:\"><D:lockdiscovery><D:activelock><D:locktype><D:write/></D:locktype><D:lockscope><D:exclusive/></D:lockscope><D:depth>0</D:depth><D:timeout>Second-3600</D:timeout><D:locktoken><D:href>\(token)</D:href></D:locktoken></D:activelock></D:lockdiscovery></D:prop>"
        send(created ? "201 Created" : "200 OK", type: "application/xml; charset=utf-8", body: Data(xml.utf8), extra: ["Lock-Token: <\(token)>"])
    }
}
