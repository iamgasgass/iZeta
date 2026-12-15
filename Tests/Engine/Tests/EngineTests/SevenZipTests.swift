import XCTest
@testable import Engine

/// 7z cifrati: creati sia dal motore dell'app sia da 7-Zip ufficiale (`7zz`, se presente).
final class SevenZipTests: XCTestCase {
    private var work: URL!
    private var source: URL!
    private let password = "Pàss wörd-ÆØ 🔐 123"

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("7z-\(UUID().uuidString)", isDirectory: true)
        source = work.appendingPathComponent("Cartella", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: source.appendingPathComponent("sub/profonda", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: source.appendingPathComponent("vuota", isDirectory: true), withIntermediateDirectories: true)
        try Data("ciao mondo\n".utf8).write(to: source.appendingPathComponent("leggimi.txt"))
        try Data().write(to: source.appendingPathComponent("vuoto.bin"))
        try Data(String(repeating: "testo ripetuto ", count: 50_000).utf8)
            .write(to: source.appendingPathComponent("sub/ripetuto.txt"))
        var rng = SystemRandomNumberGenerator()
        let random = Data((0..<(3 << 20)).map { _ in UInt8.random(in: 0...255, using: &rng) })
        try random.write(to: source.appendingPathComponent("sub/profonda/casuale.bin"))
        try Data("è già ünïcödé ✓".utf8).write(to: source.appendingPathComponent("sub/àccénti è ✓.txt"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: work)
    }

    // MARK: Utilità

    private func createWithApp(_ name: String, password: String?, encryptNames: Bool) throws -> URL {
        let dst = work.appendingPathComponent(name)
        var o = CreateOptions()
        o.format = .sevenZip
        o.password = password ?? ""
        o.encryptFileNames = encryptNames
        o.sevenZipLevel = 5
        try ArchiveCreator.create(from: [source], to: dst, options: o, progress: ArchiveProgress())
        return dst
    }

    private static let sevenZip: String? = {
        for p in ["/opt/homebrew/bin/7zz", "/usr/local/bin/7zz", "/opt/homebrew/bin/7z", "/usr/local/bin/7z"]
        where FileManager.default.isExecutableFile(atPath: p) { return p }
        return nil
    }()

    private func createWith7Zip(_ name: String, _ args: [String]) throws -> URL {
        guard let tool = Self.sevenZip else { throw XCTSkip("7-Zip (7zz) non installato") }
        let dst = work.appendingPathComponent(name)
        let status = Self.spawn(tool, ["a", "-bso0", "-bsp0"] + args + [dst.path, source.path])
        XCTAssertEqual(status, 0, "7zz \(args)")
        return dst
    }

    /// Verifica con 7-Zip ufficiale un archivio creato da iZeta (`7zz t`).
    private func verifyWith7Zip(_ url: URL, password: String?) throws -> Bool {
        guard let tool = Self.sevenZip else { throw XCTSkip("7-Zip (7zz) non installato") }
        return Self.spawn(tool, ["t", "-bso0", "-bse0", "-bsp0", "-p\(password ?? "")", url.path]) == 0
    }

    /// Avvia un programma passando gli argomenti esattamente come byte UTF-8.
    /// (`Process` li converte nella rappresentazione del file system, che scompone gli accenti
    /// in NFD: «à» arriverebbe a 7-Zip come «a» + accento, cioè un'altra password.)
    private static func spawn(_ tool: String, _ args: [String]) -> Int32 {
        let all = [tool] + args
        var argv: [UnsafeMutablePointer<CChar>?] = all.map { strdup($0) } + [nil]
        let environment: [String] = ["LANG=en_US.UTF-8", "LC_ALL=en_US.UTF-8", "PATH=/usr/bin:/bin"]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, tool, nil, nil, &argv, &envp) == 0 else { return -1 }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        return (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
    }

    private func expectError(_ expected: ArchiveError, file: StaticString = #filePath, line: UInt = #line,
                             _ body: () throws -> Void) {
        do {
            try body()
            XCTFail("atteso \(expected), nessun errore", file: file, line: line)
        } catch let e as ArchiveError {
            XCTAssertEqual(e, expected, file: file, line: line)
        } catch {
            XCTFail("atteso \(expected), ricevuto \(error)", file: file, line: line)
        }
    }

    /// Confronta i file estratti con l'originale, byte per byte.
    private func assertSameTree(_ extracted: URL, emptyDirs: Bool = true,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        let fm = FileManager.default
        let en = fm.enumerator(at: source, includingPropertiesForKeys: [.isDirectoryKey])!
        var count = 0
        while let u = en.nextObject() as? URL {
            let rel = String(u.standardizedFileURL.path.dropFirst(source.standardizedFileURL.path.count + 1))
            if !emptyDirs && rel == "vuota" { continue }
            let other = extracted.appendingPathComponent("Cartella").appendingPathComponent(rel)
            var isDir: ObjCBool = false
            XCTAssertTrue(fm.fileExists(atPath: other.path, isDirectory: &isDir), "manca \(rel)", file: file, line: line)
            if (try u.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true {
                XCTAssertTrue(isDir.boolValue, "\(rel) dovrebbe essere una cartella", file: file, line: line)
            } else {
                XCTAssertEqual(try Data(contentsOf: u), try Data(contentsOf: other), "contenuto diverso: \(rel)", file: file, line: line)
                count += 1
            }
        }
        XCTAssertEqual(count, 5, file: file, line: line)
    }

    private func checkEncryptedArchive(_ url: URL, namesHidden: Bool, emptyDirs: Bool = true) throws {
        XCTAssertEqual(ArchiveFormat.detect(url), .sevenZip)
        XCTAssertEqual(SevenZipProbe.headerIsEncrypted(url), namesHidden)

        let reader: ArchiveReader
        if namesHidden {
            expectError(.passwordRequired) { _ = try ArchiveService.open(url) }
            expectError(.wrongPassword) { _ = try ArchiveService.open(url, password: "sbagliata") }
            reader = try ArchiveService.open(url, password: password)
        } else {
            reader = try ArchiveService.open(url)
            XCTAssertTrue(reader.entries.contains { $0.path == "Cartella/sub/profonda/casuale.bin" })
            let file = reader.entries.first { $0.path == "Cartella/leggimi.txt" }!
            expectError(.passwordRequired) { _ = try reader.data(of: file, password: nil) }
            expectError(.wrongPassword) { _ = try reader.data(of: file, password: "sbagliata") }
        }
        XCTAssertTrue(reader.needsPassword)
        XCTAssertTrue(reader.checkPassword(password))
        XCTAssertFalse(reader.checkPassword("sbagliata"))
        XCTAssertEqual(reader.fileCount, 5)
        if emptyDirs { XCTAssertTrue(reader.entries.contains { $0.path == "Cartella/vuota" && $0.isDirectory }) }
        XCTAssertTrue(reader.entries.contains { $0.path == "Cartella/sub/àccénti è ✓.txt" })

        // anteprima di una voce singola
        let readme = reader.entries.first { $0.path == "Cartella/leggimi.txt" }!
        XCTAssertEqual(try reader.data(of: readme, password: password), Data("ciao mondo\n".utf8))

        // estrazione completa (in blocco) e confronto
        let out = work.appendingPathComponent("out-\(url.lastPathComponent)")
        let r = try ArchiveService.extract(reader, to: out, password: password, overwrite: .replace, progress: ArchiveProgress())
        XCTAssertTrue(r.failures.isEmpty, "\(r.failures)")
        try assertSameTree(out, emptyDirs: emptyDirs)

        // estrazione con password errata
        if !namesHidden {
            let bad = work.appendingPathComponent("bad-\(url.lastPathComponent)")
            expectError(.wrongPassword) {
                _ = try ArchiveService.extract(reader, to: bad, password: "sbagliata", overwrite: .replace, progress: ArchiveProgress())
            }
        }

        // test di integrità
        XCTAssertEqual(try ArchiveService.test(reader, password: password, progress: ArchiveProgress()).count, 0)
        if !namesHidden {
            expectError(.wrongPassword) { _ = try ArchiveService.test(reader, password: "sbagliata", progress: ArchiveProgress()) }
        }

        // annullamento
        let cancelled = ArchiveProgress()
        cancelled.cancel()
        expectError(.cancelled) {
            _ = try ArchiveService.extract(reader, to: work.appendingPathComponent("annullato"), password: password,
                                           overwrite: .replace, progress: cancelled)
        }
    }

    // MARK: Archivi creati da iZeta

    func testAppEncryptedNames() throws {
        try checkEncryptedArchive(try createWithApp("nomi-cifrati.7z", password: password, encryptNames: true),
                                  namesHidden: true, emptyDirs: false)
    }

    func testAppEncryptedContentOnly() throws {
        try checkEncryptedArchive(try createWithApp("contenuto-cifrato.7z", password: password, encryptNames: false),
                                  namesHidden: false, emptyDirs: false)
    }

    func testAppPlain() throws {
        let url = try createWithApp("normale.7z", password: nil, encryptNames: false)
        XCTAssertFalse(SevenZipProbe.headerIsEncrypted(url))
        let reader = try ArchiveService.open(url)
        XCTAssertFalse(reader.needsPassword)
        let out = work.appendingPathComponent("out-normale")
        let r = try ArchiveService.extract(reader, to: out, password: nil, overwrite: .replace, progress: ArchiveProgress())
        XCTAssertTrue(r.failures.isEmpty)
        try assertSameTree(out, emptyDirs: false)
        XCTAssertEqual(try ArchiveService.test(reader, password: nil, progress: ArchiveProgress()).count, 0)
    }

    // MARK: Archivi creati da 7-Zip

    func test7ZipEncryptedNamesAES() throws {
        try checkEncryptedArchive(try createWith7Zip("7zz-mhe.7z", ["-p\(password)", "-mhe=on"]), namesHidden: true)
    }

    func test7ZipEncryptedContentAES() throws {
        try checkEncryptedArchive(try createWith7Zip("7zz-aes.7z", ["-p\(password)", "-mhe=off"]), namesHidden: false)
    }

    func test7ZipEncryptedNonSolidLZMA() throws {
        try checkEncryptedArchive(try createWith7Zip("7zz-lzma.7z", ["-p\(password)", "-mhe=on", "-m0=LZMA", "-ms=off"]),
                                  namesHidden: true)
    }

    func test7ZipEncryptedPPMd() throws {
        try checkEncryptedArchive(try createWith7Zip("7zz-ppmd.7z", ["-p\(password)", "-mhe=on", "-m0=PPMd"]), namesHidden: true)
    }

    func test7ZipEncryptedFilterARM64() throws {
        try checkEncryptedArchive(try createWith7Zip("7zz-bcj.7z", ["-p\(password)", "-mhe=off", "-mf=ARM64"]),
                                  namesHidden: false)
    }

    func test7ZipEncryptedHeaderUncompressed() throws {
        try checkEncryptedArchive(try createWith7Zip("7zz-hc.7z", ["-p\(password)", "-mhe=on", "-mhc=off"]), namesHidden: true)
    }

    /// BZip2 non è nel motore principale: deve intervenire la riserva SWCompression.
    func test7ZipPlainBZip2Fallback() throws {
        let url = try createWith7Zip("7zz-bzip2.7z", ["-m0=BZip2"])
        let reader = try ArchiveService.open(url)
        let out = work.appendingPathComponent("out-bzip2")
        let r = try ArchiveService.extract(reader, to: out, password: nil, overwrite: .replace, progress: ArchiveProgress())
        XCTAssertTrue(r.failures.isEmpty, "\(r.failures)")
        try assertSameTree(out)
        XCTAssertEqual(try ArchiveService.test(reader, password: nil, progress: ArchiveProgress()).count, 0)
    }

    /// Un archivio cifrato (non solido) danneggiato in un file: la password resta valida e il
    /// test indica proprio il file guasto, senza scambiarlo per una password errata.
    func testCorruptedEncryptedArchive() throws {
        let url = try createWith7Zip("danneggiato.7z", ["-p\(password)", "-mhe=off", "-ms=off"])
        var data = try Data(contentsOf: url)
        let mid = data.count / 2
        for i in mid..<(mid + 256) { data[i] ^= 0x5A }
        try data.write(to: url)
        let reader = try ArchiveService.open(url)
        XCTAssertTrue(reader.checkPassword(password))
        let problems = try ArchiveService.test(reader, password: password, progress: ArchiveProgress())
        XCTAssertTrue(problems.contains { $0.0.hasSuffix("casuale.bin") }, "\(problems)")
        XCTAssertFalse(problems.contains { $0.0.hasSuffix("leggimi.txt") }, "\(problems)")
    }

    /// Password ASCII, accentate ed emoji: compatibilità in entrambe le direzioni con 7-Zip.
    func testPasswordInterop() throws {
        var report: [String] = []
        for (n, pw) in ["abc123", "Pàss wörd-ÆØ", "ключ 密码", "emoji 🔐"].enumerated() {
            let fromTool = try createWith7Zip("interop-\(n).7z", ["-p\(pw)", "-mhe=on"])
            let opened = (try? ArchiveService.open(fromTool, password: pw)) != nil
            let fromApp = try createWithApp("interop-app-\(n).7z", password: pw, encryptNames: true)
            let verified = try verifyWith7Zip(fromApp, password: pw)
            report.append("«\(pw)»: 7-Zip→iZeta \(opened ? "OK" : "NO"), iZeta→7-Zip \(verified ? "OK" : "NO")")
        }
        print("INTEROP\n" + report.joined(separator: "\n"))
        XCTAssertFalse(report.contains { $0.contains("NO") }, report.joined(separator: "\n"))
    }
}
