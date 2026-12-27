import XCTest
@testable import Engine

/// Server HTTP/WebDAV con curl e con il client dell'app; client FTP e FTPS con un server vero.
final class NetworkTests: XCTestCase {
    private var work: URL!
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        work = fm.temporaryDirectory.appendingPathComponent("rete-\(UUID().uuidString)", isDirectory: true)
        root = work.appendingPathComponent("condivisa", isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("Cartella è"), withIntermediateDirectories: true)
        try Data("ciao mondo".utf8).write(to: root.appendingPathComponent("file uno.txt"))
        try Data("segreto".utf8).write(to: work.appendingPathComponent("fuori.txt"))
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: work) }

    private func serve(_ change: (inout HTTPFileServer.Configuration) -> Void = { _ in }) throws -> (HTTPFileServer, Int) {
        var c = HTTPFileServer.Configuration(root: root)
        c.port = 0
        change(&c)
        let s = HTTPFileServer(c)
        let ready = expectation(description: "server pronto")
        s.onState = { XCTAssertNil($0); ready.fulfill() }
        try s.start()
        wait(for: [ready], timeout: 10)
        s.onState = nil
        return (s, Int(try XCTUnwrap(s.port)))
    }

    private func curl(_ args: [String]) throws -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = ["-s", "--max-time", "20", "--path-as-is"] + args
        p.standardOutput = pipe
        try p.run()
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }

    private func status(_ args: [String]) throws -> String { try curl(["-o", "/dev/null", "-w", "%{http_code}"] + args) }

    func testServerBasics() throws {
        let (s, port) = try serve()
        defer { s.stop() }
        let base = "http://127.0.0.1:\(port)"
        XCTAssertTrue(try curl([base + "/"]).contains("file uno.txt"))
        XCTAssertEqual(try curl([base + "/file%20uno.txt"]), "ciao mondo")
        XCTAssertEqual(try curl(["-r", "5-", base + "/file%20uno.txt"]), "mondo")
        XCTAssertEqual(try curl(["-r", "-3", base + "/file%20uno.txt"]), "ndo")
        XCTAssertEqual(try status(["-r", "50-", base + "/file%20uno.txt"]), "416")
        XCTAssertEqual(try status(["-I", base + "/file%20uno.txt"]), "200")
        // niente uscita dalla cartella condivisa
        for p in ["/../fuori.txt", "/%2e%2e/fuori.txt", "/..%2ffuori.txt", "/download?path=../fuori.txt"] {
            XCTAssertEqual(try status([base + p]), "404", p)
        }
        try fm.createSymbolicLink(at: root.appendingPathComponent("scappatoia"), withDestinationURL: work)
        XCTAssertEqual(try status([base + "/scappatoia/fuori.txt"]), "404")
        // caricamento a lunghezza nota e a blocchi, come fa il Finder
        let big = work.appendingPathComponent("grande.bin")
        try Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: big)
        XCTAssertEqual(try status(["-T", big.path, base + "/a.bin"]), "201")
        XCTAssertEqual(try status(["-T", big.path, base + "/a.bin"]), "204")
        XCTAssertEqual(try status(["-T", big.path, "-H", "Transfer-Encoding: chunked", base + "/b.bin"]), "201")
        for n in ["a.bin", "b.bin"] { XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(n)), try Data(contentsOf: big)) }
        XCTAssertEqual(try status(["--data-binary", "@" + big.path, base + "/upload?path=&name=..%2F..%2Fc.bin"]), "200")
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("c.bin").path))
        // comandi inviati da un altro sito
        XCTAssertEqual(try status(["-X", "POST", "-H", "Origin: http://altro.example", base + "/delete?path=a.bin"]), "403")
        XCTAssertEqual(try status(["-X", "POST", "-H", "Origin: " + base, base + "/delete?path=a.bin"]), "303")
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("a.bin").path))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix(".izeta-") })
    }

    func testLoginAndReadOnly() throws {
        let (s, port) = try serve { $0.user = "io"; $0.password = "pàss:word"; $0.readOnly = true }
        defer { s.stop() }
        let base = "http://127.0.0.1:\(port)"
        XCTAssertEqual(try status([base + "/"]), "401")
        XCTAssertEqual(try status(["-u", "io:sbagliata", base + "/"]), "401")
        XCTAssertEqual(try status(["-u", "io:pàss:word", base + "/"]), "200")
        for m in ["DELETE", "MKCOL", "LOCK", "PROPPATCH"] { XCTAssertEqual(try status(["-u", "io:pàss:word", "-X", m, base + "/file%20uno.txt"]), "403", m) }
        XCTAssertEqual(try status(["-u", "io:pàss:word", "-T", work.appendingPathComponent("fuori.txt").path, base + "/x"]), "403")
        XCTAssertTrue(try curl(["-u", "io:pàss:word", "-X", "PROPFIND", "-H", "Depth: 1", base + "/"]).contains("Cartella%20"))
    }

    private func exercise(_ fs: RemoteFileSystem, _ base: String) async throws {
        try await fs.connect()
        let p = ArchiveProgress()
        let dir = RemotePath.join(base, "prova \(UUID().uuidString.prefix(6)) è")
        try await fs.makeDirectory(dir)
        let present = try await fs.list(base)
        XCTAssertTrue(present.contains { $0.path.precomposedStringWithCanonicalMapping == dir.precomposedStringWithCanonicalMapping && $0.isDirectory })
        let local = work.appendingPathComponent("albero", isDirectory: true)
        try fm.createDirectory(at: local.appendingPathComponent("sotto"), withIntermediateDirectories: true)
        let big = Data((0..<2_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        try big.write(to: local.appendingPathComponent("sotto/grande #1 100%.bin"))
        try Data().write(to: local.appendingPathComponent("vuoto.txt"))
        try await fs.uploadTree(local, into: dir, progress: p)
        try await fs.uploadTree(local, into: dir, progress: p)
        var list = try await fs.list(dir + "/albero")
        XCTAssertEqual(Set(list.map(\.name)), ["sotto", "vuoto.txt"])
        list = try await fs.list(dir + "/albero/sotto")
        XCTAssertEqual(list.first?.size, Int64(big.count))
        XCTAssertNotNil(list.first?.modified)
        try await fs.rename(dir + "/albero", to: dir + "/rinominato")
        let folder = try await fs.list(dir)
        XCTAssertEqual(folder.map(\.name), ["rinominato"])
        let out = work.appendingPathComponent("scaricati", isDirectory: true)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let got = try await fs.downloadTree(folder[0], into: out, progress: p)
        XCTAssertEqual(try Data(contentsOf: got.appendingPathComponent("sotto/grande #1 100%.bin")), big)
        XCTAssertEqual(try Data(contentsOf: got.appendingPathComponent("vuoto.txt")).count, 0)
        try await fs.removeTree(RemoteEntry(path: dir, isDirectory: true), progress: p)
        let left = try await fs.list(base)
        XCTAssertFalse(left.contains { $0.path.precomposedStringWithCanonicalMapping == dir.precomposedStringWithCanonicalMapping })
        await fs.disconnect()
    }

    func testWebDAVRoundTrip() async throws {
        let (s, port) = try serve { $0.user = "io"; $0.password = "segreta" }
        defer { s.stop() }
        var server = RemoteServer(kind: .webdav, host: "127.0.0.1", port: port, user: "io")
        try await exercise(try WebDAVClient(server: server, password: "segreta"), "/")
        try await exercise(try WebDAVClient(server: server, password: "segreta"), "/Cartella è")
        do {
            try await WebDAVClient(server: server, password: "no").connect()
            XCTFail("password sbagliata accettata")
        } catch { XCTAssertEqual(error as? RemoteError, .authentication) }
        server.path = "/inesistente"
        do {
            try await WebDAVClient(server: server, password: "segreta").connect()
            XCTFail("cartella inesistente accettata")
        } catch {}
    }

    private func ftpPort(_ name: String) throws -> Int {
        guard let v = ProcessInfo.processInfo.environment[name], let p = Int(v) else { throw XCTSkip("server FTP di prova non avviato") }
        return p
    }

    func testFTP() async throws {
        let server = RemoteServer(kind: .ftp, host: "127.0.0.1", port: try ftpPort("IZETA_FTP_PORT"), user: "prova")
        try await exercise(FTPClient(server: server, password: "segreta"), "/")
        do {
            try await FTPClient(server: server, password: "no").connect()
            XCTFail("password sbagliata accettata")
        } catch { XCTAssertEqual(error as? RemoteError, .authentication) }
    }

    func testFTPS() async throws {
        var server = RemoteServer(kind: .ftps, host: "127.0.0.1", port: try ftpPort("IZETA_FTPS_PORT"), user: "prova")
        server.allowsUntrustedCertificate = true
        try await exercise(FTPClient(server: server, password: "segreta"), "/")
        server.allowsUntrustedCertificate = false
        do {
            try await FTPClient(server: server, password: "segreta").connect()
            XCTFail("certificato non riconosciuto accettato")
        } catch { XCTAssertEqual(error as? RemoteError, .untrustedCertificate) }
    }

    func testSFTP() async throws {
        let port = try ftpPort("IZETA_SFTP_PORT")
        let env = ProcessInfo.processInfo.environment
        let key = try String(contentsOfFile: try XCTUnwrap(env["IZETA_SFTP_KEY"]), encoding: .utf8)
        var server = RemoteServer(kind: .sftp, host: "127.0.0.1", port: port, user: NSUserName())
        server.usesPrivateKey = true
        // la prima volta la chiave va confermata
        var fingerprint = ""
        do {
            try await SFTPFileSystem(server: server, secret: "", privateKey: key).connect()
            XCTFail("chiave del server accettata senza conferma")
        } catch RemoteError.untrustedHostKey(let f, let known) {
            fingerprint = f
            XCTAssertFalse(known)
        }
        XCTAssertEqual(fingerprint, try XCTUnwrap(env["IZETA_SFTP_FINGERPRINT"]))
        server.hostKey = "SHA256:altra"
        do {
            try await SFTPFileSystem(server: server, secret: "", privateKey: key).connect()
            XCTFail("chiave del server cambiata e accettata")
        } catch { XCTAssertEqual(error as? RemoteError, .untrustedHostKey(fingerprint: fingerprint, known: true)) }
        server.hostKey = fingerprint
        let c = SFTPFileSystem(server: server, secret: "", privateKey: key)
        let home = try await c.home()
        XCTAssertTrue(home.hasPrefix("/"))
        try await exercise(c, try XCTUnwrap(env["IZETA_SFTP_ROOT"]))
    }

    func testSMB() async throws {
        let server = RemoteServer(kind: .smb, host: "127.0.0.1", port: try ftpPort("IZETA_SMB_PORT"), user: NSUserName())
        let c = SMBFileSystem(server: server, password: "segreta")
        let shares = try await c.list("/")
        XCTAssertTrue(shares.contains { $0.name == "prova" && $0.isDirectory }, "\(shares.map(\.name))")
        try await exercise(c, "/prova")
        do {
            try await SMBFileSystem(server: server, password: "no").connect()
            XCTFail("password sbagliata accettata")
        } catch { XCTAssertEqual(error as? RemoteError, .authentication) }
    }

    func testFTPListings() throws {
        let now = ISO8601DateFormatter().date(from: "2026-03-01T12:00:00Z")!
        let u = try XCTUnwrap(FTPClient.parseListLine("-rwxr-x---   1 user  group     1234 Dec 31 23:59 un nome  doppio.txt", in: "/a", now: now))
        XCTAssertEqual(u.path, "/a/un nome  doppio.txt")
        XCTAssertEqual(u.size, 1234)
        XCTAssertEqual(u.permissions, 0o750)
        XCTAssertEqual(u.modified, ISO8601DateFormatter().date(from: "2025-12-31T23:59:00Z"))
        let l = try XCTUnwrap(FTPClient.parseListLine("lrwxrwxrwx 1 0 0 7 Jan  5 2024 bin -> usr/bin", in: "/"))
        XCTAssertEqual(l.path, "/bin")
        XCTAssertTrue(l.isSymlink)
        let w = try XCTUnwrap(FTPClient.parseListLine("02-14-24  03:05PM       <DIR>          Program Files", in: "/"))
        XCTAssertTrue(w.isDirectory)
        XCTAssertEqual(w.name, "Program Files")
        XCTAssertEqual(w.modified, ISO8601DateFormatter().date(from: "2024-02-14T15:05:00Z"))
        XCTAssertNil(FTPClient.parseListLine("total 12", in: "/"))
        XCTAssertNil(FTPClient.parseListLine("drwxr-xr-x 2 0 0 4096 Jan  5 2024 ..", in: "/"))
        let m = try XCTUnwrap(FTPClient.parseMachineLine("type=dir;modify=20240102030405;UNIX.mode=0755; una cartella", in: "/x"))
        XCTAssertEqual(m.path, "/x/una cartella")
        XCTAssertEqual(m.permissions, 0o755)
        XCTAssertNil(FTPClient.parseMachineLine("type=cdir; .", in: "/x"))
        XCTAssertEqual(FTPClient.passivePort("Entering Passive Mode (10,0,0,1,4,5)"), 1029)
        XCTAssertEqual(FTPClient.extendedPort("Entering Extended Passive Mode (|||6446|)"), 6446)
    }
}
