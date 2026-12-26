import XCTest
@testable import Engine

/// Formati aggiunti con ArchiveCodecs e XARReader, su archivi prodotti da altri programmi.
final class FormatsTests: XCTestCase {
    private var work: URL!
    /// Contenuto degli archivi di prova generati ("riga 0\n"…"riga 19999\n").
    private let lines = Data((0..<20_000).map { "riga \($0)\n" }.joined().utf8)

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("formati-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: work) }

    private func fixture(_ name: String) throws -> URL {
        let u = try XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("Fixtures/\(name)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: u.path), name)
        return u
    }

    private func names(_ r: ArchiveReader) -> [String] { r.entries.filter { !$0.isDirectory }.map(\.path).sorted() }

    /// Apre, controlla l'elenco e verifica tutte le voci (CRC compresi).
    @discardableResult
    private func check(_ name: String, _ format: ArchiveFormat, _ expected: [String]? = nil, encoding: String.Encoding? = nil,
                       file: StaticString = #filePath, line: UInt = #line) throws -> ArchiveReader {
        let r = try ArchiveService.open(try fixture(name), encoding: encoding)
        XCTAssertEqual(r.base.format, format, name, file: file, line: line)
        if let expected { XCTAssertEqual(names(r), expected.sorted(), name, file: file, line: line) }
        let problems = try ArchiveService.test(r, password: nil, progress: ArchiveProgress())
        XCTAssertTrue(problems.isEmpty, "\(name): \(problems)", file: file, line: line)
        return r
    }

    private func content(_ r: ArchiveReader, _ path: String) throws -> Data {
        try r.data(of: try XCTUnwrap(r.entries.first { $0.path == path }, path), password: nil)
    }

    func testCAB() throws {
        for f in ["mszip.cab", "lzx.cab"] {
            let r = try check(f, .cab, ["empty", "zero", "dir1/file1", "dir2/file2"])
            XCTAssertEqual(try content(r, "zero"), Data(count: 33_000), f)
            // voce precedente a quella appena letta: si riparte dall'inizio
            XCTAssertEqual(try content(r, "dir2/file2").count, 78)
            XCTAssertEqual(try content(r, "dir1/file1").count, 60)
        }
        let r = try check("sjis.cab", .cab, encoding: .shiftJIS)
        XCTAssertTrue(names(r).allSatisfy { $0.hasPrefix("表") && $0.contains("/") }, "\(names(r))")
    }

    func testLHA() throws {
        let r = try check("header2.lzh", .lha, ["dir2/symlink1", "dir2/symlink2", "file1", "file2"])
        XCTAssertEqual(r.entries.first { $0.path == "dir2/symlink1" }?.linkTarget, "../file1")
        XCTAssertTrue(r.entries.contains { $0.path == "dir" && $0.isDirectory })
        try check("sjis.lzh", .lha, ["漢字.txt", "表.txt"])
        let u = try check("utf16.lzh", .lha)
        XCTAssertTrue(names(u).contains("テスト/äöüÄÖÜ.txt"), "\(names(u))")
    }

    func testRPMAndWARC() throws {
        try check("gzip.rpm", .rpm, ["etc/file1", "etc/file2", "etc/file3"])
        try check("pagine.warc", .warc, ["sometest.txt", "moretest.txt"])
    }

    func testCompressedTars() throws {
        for f in ["righe.tar.zst", "righe.tar.lz"] {
            let r = try check(f, .tar, ["cartella/righe.txt"])
            XCTAssertEqual(try content(r, "cartella/righe.txt"), lines, f)
        }
        let p = try check("Payload.pbzx", .cpio, ["cartella/righe.txt"])
        XCTAssertEqual(try content(p, "cartella/righe.txt"), lines)
    }

    func testZipMethods() throws {
        for (f, method) in [("ppmd8.zipx", "PPMd"), ("xz.zipx", "XZ"), ("zstd.zipx", "Zstandard"), ("lzma.zipx", "LZMA"),
                            ("bzip2.zipx", "BZip2"), ("deflate64.zip", "Deflate64")] {
            let r = try check(f, .zip)
            XCTAssertEqual(r.entries.first?.method, method, f)
            XCTAssertFalse(r.entries.isEmpty, f)
        }
        let r = try ArchiveService.open(try fixture("deflate64.zip"))
        XCTAssertEqual(try content(r, "righe.txt"), lines)
    }

    func testEncryptedPPMd() throws {
        let r = try ArchiveService.open(try fixture("aes-ppmd.zip"))
        XCTAssertTrue(r.needsPassword)
        XCTAssertFalse(r.checkPassword("sbagliata"))
        XCTAssertTrue(r.checkPassword("password"))
        let problems = try ArchiveService.test(r, password: "password", progress: ArchiveProgress())
        XCTAssertTrue(problems.isEmpty, "\(problems)")
        XCTAssertGreaterThan(r.fileCount, 1)
    }

    func testZip64() throws {
        for f in ["zip64.zip", "zip64.exe"] {
            let r = try ArchiveService.open(try fixture(f))
            XCTAssertEqual(try content(r, "ciao.txt"), Data("ciao zip64\n".utf8), f)
        }
    }

    /// pkg creato da xar di macOS, con ciascuna compressione disponibile.
    func testXAR() throws {
        let src = work.appendingPathComponent("Cartella/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try lines.write(to: src.appendingPathComponent("righe.txt"))
        try Data("è\n".utf8).write(to: work.appendingPathComponent("Cartella/accentato è.txt"))
        for compression in ["none", "gzip", "bzip2"] {
            let out = work.appendingPathComponent("\(compression).xar")
            guard run("/usr/bin/xar", ["-cf", out.path, "--compression=\(compression)", "Cartella"], cwd: work) == 0 else {
                throw XCTSkip("xar non disponibile")
            }
            let r = try ArchiveService.open(out)
            XCTAssertEqual(r.format, .xar)
            XCTAssertEqual(r.fileCount, 2, "\(names(r))")
            XCTAssertEqual(try content(r, "Cartella/sub/righe.txt"), lines, compression)
            XCTAssertTrue(r.entries.contains { $0.path.hasSuffix(".txt") && $0.path.hasPrefix("Cartella/accentato") })
        }
    }

    /// 7z preceduto da un programma, come i file autoestraenti di Windows.
    func testSelfExtracting() throws {
        let f = work.appendingPathComponent("righe.txt")
        try lines.write(to: f)
        let z = work.appendingPathComponent("a.7z"), exe = work.appendingPathComponent("setup.exe")
        var o = CreateOptions()
        o.format = .sevenZip
        try ArchiveCreator.create(from: [f], to: z, options: o, progress: ArchiveProgress())
        try (Data([0x4D, 0x5A]) + Data(repeating: 7, count: 70_000) + Data(contentsOf: z)).write(to: exe)
        let r = try ArchiveService.open(exe)
        XCTAssertEqual(try content(r, "righe.txt"), lines)
    }

    /// Dati troncati o alterati: un errore, mai un blocco o un arresto.
    func testDamaged() throws {
        var rng = SystemRandomNumberGenerator()
        for name in ["mszip.cab", "lzx.cab", "header2.lzh", "gzip.rpm", "righe.tar.zst", "righe.tar.lz", "Payload.pbzx",
                     "ppmd8.zipx", "zstd.zipx", "xz.zipx", "lzma.zipx", "deflate64.zip", "zip64.zip"] {
            let original = try Data(contentsOf: try fixture(name))
            for round in 0..<6 {
                var d = original
                if round == 0 { d = d.prefix(d.count / 2) } else {
                    for _ in 0..<4 { d[Int.random(in: 8..<d.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng) }
                }
                let u = work.appendingPathComponent("\(round)-\(name)")
                try d.write(to: u)
                if let r = try? ArchiveService.open(u) { _ = try? ArchiveService.test(r, password: nil, progress: ArchiveProgress()) }
            }
        }
    }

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
}
