import Foundation
import Network
import Observation

/// Piccolo server HTTP sulla rete locale: elenco, download (cartelle come ZIP), caricamento e nuove cartelle.
@MainActor
@Observable
final class WebServer {
    static let shared = WebServer()

    private(set) var isRunning = false
    private(set) var address: String?
    private(set) var log: [String] = []
    private(set) var uploads = 0
    var error: String?

    @ObservationIgnored private var listener: NWListener?
    private let port: UInt16 = 8080
    private let queue = DispatchQueue(label: "izeta.webserver")

    func start() {
        error = nil
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            l.newConnectionHandler = { [weak self] conn in
                guard let self else { return }
                conn.start(queue: self.queue)
                HTTPConnection(connection: conn, server: self).receiveHeader()
            }
            l.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready: self.isRunning = true; self.address = Self.wifiAddress().map { "http://\($0):\(self.port)" }
                    case .failed(let e): self.error = "Server non avviato: \(e.localizedDescription)"; self.stop()
                    default: break
                    }
                }
            }
            l.start(queue: queue)
            listener = l
        } catch {
            self.error = error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    nonisolated func note(_ s: String, uploaded: Bool = false) {
        Task { @MainActor in
            self.log.append("\(Date().formatted(date: .omitted, time: .shortened))  \(s)")
            if self.log.count > 100 { self.log.removeFirst() }
            if uploaded { self.uploads += 1 }
        }
    }

    /// Indirizzo IPv4 dell'interfaccia Wi-Fi (en0) o di un'altra interfaccia attiva.
    nonisolated static func wifiAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var fallback: String?
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ifa.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: host)
            if name == "en0" { return ip }
            if name.hasPrefix("en") || name.hasPrefix("bridge"), !ip.hasPrefix("169.254") { fallback = ip }
        }
        return fallback
    }
}

/// Una connessione HTTP/1.1 (una richiesta per connessione).
private final class HTTPConnection {
    let connection: NWConnection
    let server: WebServer
    private var buffer = Data()
    private var method = ""
    private var target = ""
    private var headers: [String: String] = [:]

    init(connection: NWConnection, server: WebServer) {
        self.connection = connection
        self.server = server
    }

    func receiveHeader() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, done, err in
            if let data { buffer.append(data) }
            if let r = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buffer[..<r.lowerBound], as: UTF8.self)
                buffer.removeSubrange(..<r.upperBound)
                parse(head)
                route()
            } else if done || err != nil || buffer.count > 256 * 1024 {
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

    private func query() -> [String: String] {
        guard let comps = URLComponents(string: target) else { return [:] }
        var q: [String: String] = [:]
        for i in comps.queryItems ?? [] { q[i.name] = i.value ?? "" }
        return q
    }

    /// Percorso della libreria indicato dalla richiesta, sempre dentro Documents.
    private func libraryURL(_ rel: String?) -> URL? {
        let clean = ArchiveEntry.normalize(rel ?? "")
        let u = Workspace.url(forRelative: clean)
        let root = Workspace.documents.standardizedFileURL.path
        let p = u.standardizedFileURL.path
        return (p == root || p.hasPrefix(root + "/")) ? u : nil
    }

    private func route() {
        let path = URLComponents(string: target)?.path ?? "/"
        let q = query()
        switch (method, path) {
        case ("GET", "/"): sendIndex(q["path"])
        case ("GET", "/download"): sendFile(q["path"])
        case ("POST", "/upload"): receiveUpload(into: q["path"])
        case ("POST", "/mkdir"):
            if let dir = libraryURL(q["path"]), let name = q["name"], !name.isEmpty {
                try? FileManager.default.createDirectory(at: FileOps.uniqueURL(dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))),
                                                         withIntermediateDirectories: true)
                server.note("Creata cartella \(name)", uploaded: true)
            }
            redirect(q["path"] ?? "")
        case ("POST", "/delete"):
            if let u = libraryURL(q["path"]), u != Workspace.documents {
                try? FileOps.moveToTrash(u)
                server.note("Eliminato \(u.lastPathComponent)", uploaded: true)
            }
            redirect(Workspace.relativePath(libraryURL(q["path"])?.deletingLastPathComponent() ?? Workspace.documents))
        default: send(status: "404 Not Found", type: "text/plain", body: Data("Non trovato".utf8))
        }
    }

    private func send(status: String, type: String, body: Data, extra: String = "") {
        var head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\(extra)\r\n"
        if head.isEmpty { head = "" }
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { [connection] _ in connection.cancel() })
    }

    private func redirect(_ rel: String) {
        let enc = rel.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        send(status: "303 See Other", type: "text/plain", body: Data(), extra: "Location: /?path=\(enc)\r\n")
    }

    private func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func sendIndex(_ rel: String?) {
        guard let dir = libraryURL(rel) else { return send(status: "400 Bad Request", type: "text/plain", body: Data()) }
        let relPath = Workspace.relativePath(dir)
        let items = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                                                                    options: [.skipsHiddenFiles])) ?? [])
            .map(FileItem.load)
            .sorted { ($0.isDirectory ? 0 : 1, $0.name.lowercased()) < ($1.isDirectory ? 0 : 1, $1.name.lowercased()) }
        func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        var rows = ""
        if !relPath.isEmpty {
            let up = (relPath as NSString).deletingLastPathComponent
            rows += "<tr><td colspan=3><a href=\"/?path=\(q(up))\">⬆︎ Cartella superiore</a></td></tr>"
        }
        for it in items {
            let r = Workspace.relativePath(it.url)
            let link = it.isDirectory ? "/?path=\(q(r))" : "/download?path=\(q(r))"
            let dl = it.isDirectory ? "<a href=\"/download?path=\(q(r))\">ZIP</a>" : "<a href=\"\(link)\" download>Scarica</a>"
            rows += """
            <tr><td>\(it.isDirectory ? "📁" : "📄") <a href="\(link)">\(esc(it.name))</a></td>
            <td>\(it.isDirectory ? "—" : it.size.byteString)</td>
            <td>\(dl) <form method=post action="/delete?path=\(q(r))" onsubmit="return confirm('Eliminare?')"><button>Elimina</button></form></td></tr>
            """
        }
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
        <div class=card><h1>iZeta</h1><div>/\(esc(relPath))</div></div>
        <div class=card><div id=drop>Trascina qui i file oppure <input type=file id=f multiple></div><progress id=p value=0 max=1 hidden></progress>
        <form method=post action="/mkdir?path=\(q(relPath))" onsubmit="this.action+='&name='+encodeURIComponent(this.n.value)">
        <p><input name=n placeholder="Nuova cartella"> <input type=submit value=Crea></p></form></div>
        <div class=card><table>\(rows.isEmpty ? "<tr><td>Cartella vuota</td></tr>" : rows)</table></div>
        <script>
        const path=\(String(data: (try? JSONSerialization.data(withJSONObject: [relPath])) ?? Data("[\"\"]".utf8), encoding: .utf8)!)[0];
        async function up(files){const p=document.getElementById('p');p.hidden=false;let i=0;
        for(const f of files){p.value=i/files.length;await fetch('/upload?path='+encodeURIComponent(path)+'&name='+encodeURIComponent(f.name),{method:'POST',body:f});i++}
        location.reload()}
        document.getElementById('f').onchange=e=>up([...e.target.files]);
        const d=document.getElementById('drop');d.ondragover=e=>{e.preventDefault()};d.ondrop=e=>{e.preventDefault();up([...e.dataTransfer.files])};
        </script></main></body></html>
        """
        send(status: "200 OK", type: "text/html; charset=utf-8", body: Data(html.utf8))
    }

    private func sendFile(_ rel: String?) {
        guard var u = libraryURL(rel), u != Workspace.documents || rel == "" else {
            return send(status: "404 Not Found", type: "text/plain", body: Data())
        }
        var temp: URL?
        if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            let z = Workspace.temp.appendingPathComponent((u == Workspace.documents ? "iZeta" : u.lastPathComponent) + ".zip")
            try? FileManager.default.removeItem(at: z)
            var o = CreateOptions()
            o.method = .deflate
            let src = u == Workspace.documents
                ? ((try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                : [u]
            guard (try? ArchiveCreator.create(from: src, to: z, options: o, progress: ArchiveProgress())) != nil else {
                return send(status: "500 Internal Server Error", type: "text/plain", body: Data())
            }
            u = z
            temp = z
        }
        guard let f = try? RandomAccessFile(url: u) else { return send(status: "404 Not Found", type: "text/plain", body: Data()) }
        let name = u.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "file"
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(f.size)\r\n"
            + "Content-Disposition: attachment; filename*=UTF-8''\(name)\r\nConnection: close\r\n\r\n"
        server.note("Scaricato \(u.lastPathComponent)")
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        var offset: UInt64 = 0
        func next() {
            guard offset < f.size, let d = try? f.read(at: offset, count: Int(min(1 << 20, f.size - offset))) else {
                connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in
                    connection.cancel()
                    if let temp { try? FileManager.default.removeItem(at: temp) }
                })
                return
            }
            offset += UInt64(d.count)
            connection.send(content: d, completion: .contentProcessed { err in
                if err == nil { next() } else { self.connection.cancel() }
            })
        }
        next()
    }

    private func receiveUpload(into rel: String?) {
        let q = query()
        guard let dir = libraryURL(rel), let rawName = q["name"], !rawName.isEmpty,
              let length = Int(headers["content-length"] ?? "") else {
            return send(status: "400 Bad Request", type: "text/plain", body: Data())
        }
        let name = (rawName as NSString).lastPathComponent
        let dst = FileOps.uniqueURL(dir.appendingPathComponent(name))
        FileManager.default.createFile(atPath: dst.path, contents: nil)
        guard let h = try? FileHandle(forWritingTo: dst) else { return send(status: "500 Internal Server Error", type: "text/plain", body: Data()) }
        var received = 0
        func write(_ d: Data) {
            let part = d.prefix(length - received)
            try? h.write(contentsOf: part)
            received += part.count
        }
        write(buffer)
        buffer.removeAll()
        func pump() {
            if received >= length {
                try? h.close()
                server.note("Ricevuto \(dst.lastPathComponent)", uploaded: true)
                send(status: "200 OK", type: "text/plain", body: Data("OK".utf8))
                return
            }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, err in
                if let data { write(data) }
                if err != nil || (done && received < length) {
                    try? h.close()
                    try? FileManager.default.removeItem(at: dst)
                    self.connection.cancel()
                    return
                }
                pump()
            }
        }
        pump()
    }
}
