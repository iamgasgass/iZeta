import XCTest
@testable import Engine

/// ZIP da varie origini ed estrazione verso percorsi "/var" e "/private/var" (stesso caso di iOS,
/// che faceva risultare "Estratti 0 file").
final class ZipTests: XCTestCase {
    private var work: URL!
    private var source: URL!

    override func setUpWithError() throws {
        // FileManager restituisce /var/folders/…, che è un collegamento a /private/var/folders/…
        work = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)", isDirectory: true)
        source = work.appendingPathComponent("Cartella", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: source.appendingPathComponent("sub/profonda"), withIntermediateDirectories: true)
        try Data("ciao\n".utf8).write(to: source.appendingPathComponent("leggimi.txt"))
        try Data(String(repeating: "riga di testo\n", count: 40_000).utf8).write(to: source.appendingPathComponent("sub/lungo.txt"))
        var rng = SystemRandomNumberGenerator()
        try Data((0..<(1 << 20)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            .write(to: source.appendingPathComponent("sub/profonda/casuale.bin"))
        try Data("àèìòù ✓".utf8).write(to: source.appendingPathComponent("sub/accentato è.txt"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: work) }

    private func run(_ tool: String, _ args: [String], cwd: URL) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.currentDirectoryURL = cwd
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    private func privateForm(_ url: URL) -> URL {
        url.path.hasPrefix("/var/") ? URL(fileURLWithPath: "/private" + url.path) : url
    }

    private func assertSameTree(_ extracted: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let fm = FileManager.default
        var count = 0
        for rel in ["leggimi.txt", "sub/lungo.txt", "sub/profonda/casuale.bin", "sub/accentato è.txt"] {
            let a = source.appendingPathComponent(rel)
            let b = extracted.appendingPathComponent("Cartella").appendingPathComponent(rel)
            guard fm.fileExists(atPath: b.path) else { XCTFail("manca \(rel) in \(extracted.path)", file: file, line: line); continue }
            XCTAssertEqual(try Data(contentsOf: a), try Data(contentsOf: b), rel, file: file, line: line)
            count += 1
        }
        XCTAssertEqual(count, 4, file: file, line: line)
    }

    /// Estrae verso entrambe le forme del percorso e controlla che i file ci siano tutti.
    private func checkExtraction(_ zip: URL, password: String? = nil) throws {
        for (n, base) in [work!, privateForm(work)].enumerated() {
            for archiveURL in [zip, privateForm(zip)] {
                let reader = try ArchiveService.open(archiveURL)
                let dest = base.appendingPathComponent("out-\(zip.lastPathComponent)-\(n)-\(UUID().uuidString.prefix(4))")
                let selected = reader.entries.filter { !ArchiveCreator.isJunkPath($0.path) }
                let r = try ArchiveService.extract(reader, entries: selected, to: dest, password: password,
                                                   overwrite: .keepBoth, progress: ArchiveProgress())
                XCTAssertEqual(r.written.count, 4, "\(zip.lastPathComponent) → \(dest.path): \(r.summary) \(r.failures)")
                XCTAssertEqual(r.skipped, 0)
                try assertSameTree(dest)
            }
        }
    }

    func testFinderZip() throws {
        let zip = work.appendingPathComponent("finder.zip")
        guard run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", "Cartella", zip.path], cwd: work) == 0
        else { throw XCTSkip("ditto non disponibile") }
        try checkExtraction(zip)
    }

    func testInfoZip() throws {
        let zip = work.appendingPathComponent("infozip.zip")
        guard run("/usr/bin/zip", ["-r", "-q", zip.path, "Cartella"], cwd: work) == 0 else { throw XCTSkip("zip non disponibile") }
        try checkExtraction(zip)
    }

    func testStreamedZipWithDataDescriptors() throws {
        // `zip -fd` forza i descrittori di dati come negli ZIP scritti in streaming (browser, server)
        let zip = work.appendingPathComponent("stream.zip")
        let script = "cd '\(work.path)' && find Cartella -type f | /usr/bin/zip -q -fd '\(zip.path)' -@"
        guard run("/bin/sh", ["-c", script], cwd: work) == 0 else { throw XCTSkip("zip -fd non disponibile") }
        try checkExtraction(zip)
    }

    func testPythonZip() throws {
        let zip = work.appendingPathComponent("python.zip")
        let py = "import zipfile,os\nz=zipfile.ZipFile('\(zip.path)','w',zipfile.ZIP_DEFLATED)\nfor r,d,f in os.walk('Cartella'):\n  for x in f: z.write(os.path.join(r,x))\nz.close()"
        guard run("/usr/bin/python3", ["-c", py], cwd: work) == 0 else { throw XCTSkip("python3 non disponibile") }
        try checkExtraction(zip)
    }

    func testSevenZipAESZip() throws {
        let tools = ["/opt/homebrew/bin/7zz", "/usr/local/bin/7zz"].filter { FileManager.default.isExecutableFile(atPath: $0) }
        guard let tool = tools.first else { throw XCTSkip("7zz non installato") }
        let zip = work.appendingPathComponent("aes.zip")
        XCTAssertEqual(run(tool, ["a", "-tzip", "-mem=AES256", "-psegreta", zip.path, "Cartella"], cwd: work), 0)
        let reader = try ArchiveService.open(zip)
        XCTAssertTrue(reader.needsPassword)
        XCTAssertTrue(reader.checkPassword("segreta"))
        XCTAssertFalse(reader.checkPassword("sbagliata"))
        try checkExtraction(zip, password: "segreta")
    }

    /// Archivio creato da iZeta partendo dalla forma "/private/var" della cartella: la struttura
    /// delle sottocartelle deve restare intatta (prima veniva appiattita).
    func testAppZipKeepsStructure() throws {
        for (n, src) in [source!, privateForm(source)].enumerated() {
            let zip = work.appendingPathComponent("app-\(n).zip")
            var o = CreateOptions()
            o.format = .zip
            try ArchiveCreator.create(from: [src], to: zip, options: o, progress: ArchiveProgress())
            let paths = Set(try ArchiveService.open(zip).entries.map(\.path))
            XCTAssertTrue(paths.contains("Cartella/sub/profonda/casuale.bin"), "\(paths.sorted())")
            try checkExtraction(zip)
        }
    }

    func testZipSlipIsBlocked() throws {
        XCTAssertFalse(ArchiveService.isSafeRelative("../fuori.txt"))
        XCTAssertFalse(ArchiveService.isSafeRelative("/assoluto"))
        XCTAssertTrue(ArchiveService.isSafeRelative("a/b/c.txt"))
        XCTAssertTrue(ArchiveService.linkStaysInside("../x", from: "a/b"))
        XCTAssertFalse(ArchiveService.linkStaysInside("../../../x", from: "a/b"))
        XCTAssertFalse(ArchiveService.linkStaysInside("/etc/passwd", from: "a"))
    }
}
