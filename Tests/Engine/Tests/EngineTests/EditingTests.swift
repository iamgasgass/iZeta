import XCTest
@testable import Engine

/// Creazione nei nuovi formati, parti, modifica degli ZIP e conversione.
final class EditingTests: XCTestCase {
    private var work: URL!
    private var source: URL!
    private let files = ["leggimi.txt", "sub/lungo.txt", "sub/casuale.bin", "sub/è vuoto.txt"]

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("modifica-\(UUID().uuidString)", isDirectory: true)
        source = work.appendingPathComponent("Cartella", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("sub"), withIntermediateDirectories: true)
        var rng = SystemRandomNumberGenerator()
        try Data("ciao\n".utf8).write(to: source.appendingPathComponent("leggimi.txt"))
        try Data(String(repeating: "riga di testo\n", count: 40_000).utf8).write(to: source.appendingPathComponent("sub/lungo.txt"))
        try Data((0..<300_000).map { _ in UInt8.random(in: 0...255, using: &rng) }).write(to: source.appendingPathComponent("sub/casuale.bin"))
        try Data().write(to: source.appendingPathComponent("sub/è vuoto.txt"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: work) }

    private func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.currentDirectoryURL = work
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    private func assertComplete(_ r: ArchiveReader, password: String? = nil, _ label: String,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        for f in files {
            let e = try XCTUnwrap(r.entries.first { $0.path.precomposedStringWithCanonicalMapping == "Cartella/" + f },
                                  "\(label): manca \(f)", file: file, line: line)
            XCTAssertEqual(try r.data(of: e, password: password), try Data(contentsOf: source.appendingPathComponent(f)),
                           "\(label): \(f)", file: file, line: line)
        }
    }

    private func make(_ format: CreateFormat, _ name: String, _ change: (inout CreateOptions) -> Void = { _ in }) throws -> URL {
        var o = CreateOptions()
        o.format = format
        change(&o)
        let u = work.appendingPathComponent(name + "." + format.fileExtension)
        try ArchiveCreator.create(from: [source], to: u, options: o, progress: ArchiveProgress())
        return u
    }

    func testLevels() throws {
        for format in CreateFormat.allCases where !format.singleFileOnly && format.supportsLevel {
            for level in CompressionLevel.allCases {
                let u = try make(format, "livello-\(level.rawValue)") { $0.level = level }
                try assertComplete(try ArchiveService.open(u), "\(format.label) \(level.rawValue)")
            }
        }
        for format in CreateFormat.allCases where format.singleFileOnly {
            let src = source.appendingPathComponent("sub/lungo.txt")
            var o = CreateOptions()
            o.format = format
            let u = work.appendingPathComponent("lungo.txt." + format.fileExtension)
            try ArchiveCreator.create(from: [src], to: u, options: o, progress: ArchiveProgress())
            let r = try ArchiveService.open(u)
            XCTAssertEqual(r.entries.first?.path, "lungo.txt")
            XCTAssertEqual(try r.data(of: r.entries[0], password: nil), try Data(contentsOf: src), format.label)
        }
    }

    /// La fine dei dati compressi va trovata al byte esatto, qualunque sia il contenuto.
    func testGzipEndIsExact() throws {
        var rng = SystemRandomNumberGenerator()
        for i in 0..<60 {
            let src = work.appendingPathComponent("caso-\(i).bin")
            let data = Data((0..<Int.random(in: 0...90_000, using: &rng)).map { _ in UInt8.random(in: 0...(i % 2 == 0 ? 255 : 5), using: &rng) })
            try data.write(to: src)
            var o = CreateOptions()
            o.format = .gzip
            let u = work.appendingPathComponent("caso-\(i).bin.gz")
            try ArchiveCreator.create(from: [src], to: u, options: o, progress: ArchiveProgress())
            // due membri di seguito valgono come un solo file
            let one = try Data(contentsOf: u)
            try (one + one).write(to: u)
            let r = try ArchiveService.open(u)
            XCTAssertEqual(try r.data(of: r.entries[0], password: nil), data + data)
        }
    }

    /// Gli archivi creati si aprono anche con gli strumenti di sistema.
    func testSystemToolsReadOurs() throws {
        for (tool, args, u) in [
            ("/usr/bin/unzip", ["-tq"], try make(.zip, "max") { $0.level = .best }),
            ("/usr/bin/tar", ["-tf"], try make(.tarXz, "a")),
            ("/usr/bin/tar", ["-tf"], try make(.tarBz2, "a")),
            ("/usr/bin/tar", ["-tf"], try make(.tarGz, "a")),
        ] { XCTAssertEqual(run(tool, args + [u.path]), 0, u.lastPathComponent) }
    }

    func testVolumes() throws {
        var o = CreateOptions()
        o.format = .sevenZip
        o.password = "segreta"
        o.volumeSize = 100_000
        let u = work.appendingPathComponent("parti.7z")
        let parts = try ArchiveCreator.createVolumes(from: [source], to: u, options: o, progress: ArchiveProgress())
        XCTAssertGreaterThan(parts.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: u.path))
        XCTAssertEqual(parts.first?.lastPathComponent, "parti.7z.001")
        // si apre da qualsiasi parte
        for p in [parts[0], parts[1]] {
            let (r, found) = try ArchiveService.open(p, tryingPasswords: ["no", "segreta"])
            XCTAssertEqual(found, "segreta")
            XCTAssertEqual((r as? WrappedReader)?.parts, parts.count)
            try assertComplete(r, password: found, p.lastPathComponent)
        }
        let joined = work.appendingPathComponent("unito.7z")
        try Volumes.join(parts, to: joined, progress: ArchiveProgress())
        try assertComplete(try ArchiveService.open(joined, password: "segreta"), password: "segreta", "unito")
        // parte mancante: errore chiaro
        try FileManager.default.removeItem(at: parts[1])
        XCTAssertThrowsError(try ArchiveService.open(parts[2]))
        XCTAssertThrowsError(try ArchiveService.open(work.appendingPathComponent("Cartella/leggimi.txt")))
    }

    /// ZIP diviso con "zip -s": gli indirizzi sono relativi alle parti.
    func testSplitZip() throws {
        guard run("/usr/bin/zip", ["-r", "-s", "100k", "diviso.zip", "Cartella"]) == 0 else { throw XCTSkip("zip non disponibile") }
        for ext in ["zip", "z01"] {
            try assertComplete(try ArchiveService.open(work.appendingPathComponent("diviso.\(ext)")), ext)
        }
        try FileManager.default.removeItem(at: work.appendingPathComponent("diviso.z01"))
        XCTAssertThrowsError(try ArchiveService.open(work.appendingPathComponent("diviso.zip")))
    }

    func testFirstRarPart() throws {
        for n in ["a.part1.rar", "a.part2.rar", "b.rar", "b.r00", "b.r01"] { try Data().write(to: work.appendingPathComponent(n)) }
        func first(_ n: String) -> String { Volumes.firstRarPart(work.appendingPathComponent(n)).lastPathComponent }
        XCTAssertEqual(first("a.part2.rar"), "a.part1.rar")
        XCTAssertEqual(first("b.r01"), "b.rar")
        XCTAssertEqual(first("b.rar"), "b.rar")
    }

    // MARK: Modifica degli ZIP

    private func paths(_ u: URL) throws -> Set<String> {
        Set(try ArchiveService.open(u).entries.map { $0.path.precomposedStringWithCanonicalMapping })
    }

    private func assertIntact(_ u: URL, password: String? = nil, _ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let problems = try ArchiveService.test(try ArchiveService.open(u), password: password, progress: ArchiveProgress())
        XCTAssertTrue(problems.isEmpty, "\(label): \(problems)", file: file, line: line)
        XCTAssertEqual(run("/usr/bin/unzip", (password.map { ["-P", $0] } ?? []) + ["-tq", u.path]), 0, "unzip: \(label)", file: file, line: line)
    }

    private func editRoundTrip(_ u: URL, _ label: String) throws {
        let p = ArchiveProgress()
        try assertIntact(u, "\(label) iniziale")
        try ZipEditor.apply(.rename(from: "Cartella/sub", to: "Cartella/altra è"), to: u, progress: p)
        try assertIntact(u, "\(label) rinomina")
        XCTAssertTrue(try paths(u).contains("Cartella/altra è/lungo.txt"), label)
        XCTAssertFalse(try paths(u).contains { $0.hasPrefix("Cartella/sub") }, label)
        try ZipEditor.apply(.rename(from: "Cartella/altra è", to: "Cartella/sub"), to: u, progress: p)
        try assertComplete(try ArchiveService.open(u), label)

        try ZipEditor.apply(.newFolder(path: "Nuova"), to: u, progress: p)
        XCTAssertTrue(try paths(u).contains("Nuova"), label)
        XCTAssertThrowsError(try ZipEditor.apply(.newFolder(path: "Nuova"), to: u, progress: p))
        XCTAssertThrowsError(try ZipEditor.apply(.rename(from: "Nuova", to: "Cartella"), to: u, progress: p))
        XCTAssertThrowsError(try ZipEditor.apply(.rename(from: "Cartella", to: "Cartella/dentro"), to: u, progress: p))

        // aggiunta con sostituzione
        let extra = work.appendingPathComponent("leggimi.txt")
        try Data("nuovo contenuto\n".utf8).write(to: extra)
        try ZipEditor.apply(.add(sources: [extra], folder: "Cartella", options: CreateOptions()), to: u, progress: p)
        try assertIntact(u, "\(label) aggiunta")
        let r = try ArchiveService.open(u)
        XCTAssertEqual(r.entries.filter { $0.path == "Cartella/leggimi.txt" }.count, 1, label)
        XCTAssertEqual(try r.data(of: r.entries.first { $0.path == "Cartella/leggimi.txt" }!, password: nil), Data("nuovo contenuto\n".utf8))

        try ZipEditor.apply(.comment("Prova ✓"), to: u, progress: p)
        XCTAssertEqual(try ArchiveService.open(u).comment, "Prova ✓", label)
        try ZipEditor.apply(.delete(paths: ["Cartella/sub", "Nuova"]), to: u, progress: p)
        try assertIntact(u, "\(label) eliminazione")
        XCTAssertEqual(try paths(u).subtracting(["Cartella"]), ["Cartella/leggimi.txt"], label)
    }

    func testEditOwnZip() throws { try editRoundTrip(try make(.zip, "nostro"), "iZeta") }

    /// ZIP di altri programmi: il Finder usa i descrittori dei dati in coda alle voci.
    func testEditForeignZips() throws {
        if run("/usr/bin/ditto", ["-c", "-k", "--keepParent", "Cartella", "finder.zip"]) == 0 {
            try editRoundTrip(work.appendingPathComponent("finder.zip"), "ditto")
        }
        if run("/usr/bin/zip", ["-r", "info.zip", "Cartella"]) == 0 {
            try editRoundTrip(work.appendingPathComponent("info.zip"), "zip")
        }
    }

    func testEditEncryptedZip() throws {
        for encryption in ZipWriter.Encryption.allCases {
            var o = CreateOptions()
            o.password = "pw"
            o.encryption = encryption
            let u = work.appendingPathComponent("cifrato-\(encryption.rawValue).zip")
            try ArchiveCreator.create(from: [source], to: u, options: o, progress: ArchiveProgress())
            try ZipEditor.apply(.rename(from: "Cartella/leggimi.txt", to: "Cartella/altro.txt"), to: u, progress: ArchiveProgress())
            try ZipEditor.apply(.rename(from: "Cartella/altro.txt", to: "Cartella/leggimi.txt"), to: u, progress: ArchiveProgress())
            let r = try ArchiveService.open(u)
            XCTAssertTrue(r.needsPassword)
            try assertComplete(r, password: "pw", "\(encryption)")
        }
    }

    // MARK: Conversione

    func testConvert() throws {
        let zip = try make(.zip, "origine")
        for format in [CreateFormat.sevenZip, .tarZst, .tarXz, .zip] {
            var o = CreateOptions()
            o.format = format
            if format.supportsPassword { o.password = "nuova" }
            let dst = work.appendingPathComponent("convertito." + format.fileExtension)
            let out = try ArchiveConverter.convert(try ArchiveService.open(zip), password: nil, to: dst, options: o, progress: ArchiveProgress())
            XCTAssertEqual(out, [dst])
            let (r, found) = try ArchiveService.open(dst, tryingPasswords: ["nuova"])
            XCTAssertEqual(r.needsPassword, format.supportsPassword)
            try assertComplete(r, password: found, format.label)
        }
    }
}
