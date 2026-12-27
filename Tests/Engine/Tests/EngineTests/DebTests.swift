import XCTest
@testable import Engine

/// Creazione, lettura e scomposizione dei pacchetti .deb, verificate anche con dpkg-deb.
final class DebTests: XCTestCase {
    private var work: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        work = fm.temporaryDirectory.appendingPathComponent("deb-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: work) }

    private func write(_ text: String, _ path: String, mode: Int = 0o644) throws {
        let u = work.appendingPathComponent(path)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: u.path)
    }

    private let long = "Library/Una cartella con un nome piuttosto lungo/" + String(repeating: "è lungo ", count: 14) + "/file.txt"

    private func makeFolder() throws -> URL {
        try write("Package: com.esempio.prova\nVersion: 1.2-3\nArchitecture: iphoneos-arm64\nMaintainer: Prova <prova@example.com>\nDescription: Pacchetto di prova\n Seconda riga\n .\n Dopo la riga vuota\nDepends: firmware (>= 15.0)\n",
                  "pkg/DEBIAN/control")
        try write("#!/bin/sh\nexit 0\n", "pkg/DEBIAN/postinst")
        try write("vecchio\n", "pkg/DEBIAN/md5sums")
        try write("junk", "pkg/.DS_Store")
        try write("#!/bin/sh\necho ciao\n", "pkg/usr/bin/ciao")
        try write("contenuto\n", "pkg/" + long)
        try write("", "pkg/etc/vuoto.conf", mode: 0o600)
        try fm.createDirectory(at: work.appendingPathComponent("pkg/var/vuota"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: work.appendingPathComponent("pkg/usr/bin/link").path, withDestinationPath: "ciao")
        try fm.createSymbolicLink(atPath: work.appendingPathComponent("pkg/usr/bin/assoluto").path, withDestinationPath: "/usr/bin/ciao")
        return work.appendingPathComponent("pkg", isDirectory: true)
    }

    private func shell(_ tool: String, _ args: [String]) throws -> (Int32, String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }

    private var dpkg: String? { ["/opt/homebrew/bin/dpkg-deb", "/usr/local/bin/dpkg-deb"].first { fm.isExecutableFile(atPath: $0) } }

    func testBuildFromFolder() throws {
        let folder = try makeFolder()
        XCTAssertTrue(DebPackage.isPackageFolder(folder))
        for c in DebOptions.Compression.allCases {
            var o = DebOptions()
            o.compression = c
            let deb = work.appendingPathComponent("\(c.rawValue).deb")
            try DebPackage.build(try DebPackage.source(folder: folder), to: deb, options: o, progress: ArchiveProgress())
            let info = try DebPackage.read(deb)
            XCTAssertEqual(info.dataMember, c.member)
            XCTAssertEqual(info.control["Package"], "com.esempio.prova")
            XCTAssertEqual(info.control["Description"], "Pacchetto di prova\nSeconda riga\n\nDopo la riga vuota")
            XCTAssertFalse(info.control["Installed-Size"].isEmpty)
            XCTAssertEqual(Set(info.controlFiles.map(\.name)), ["postinst", "md5sums"])
            XCTAssertFalse(info.controlFiles.first { $0.name == "md5sums" }!.text.contains("vecchio"))
            let paths = info.files.map { $0.path.precomposedStringWithCanonicalMapping }
            XCTAssertTrue(paths.contains(long.precomposedStringWithCanonicalMapping))
            XCTAssertFalse(paths.contains { $0.contains("DS_Store") || $0.contains("DEBIAN") })
            XCTAssertEqual(info.files.first { $0.path == "usr/bin/ciao" }?.permissions, 0o755)
            XCTAssertEqual(info.files.first { $0.path == "usr/bin/link" }?.linkTarget, "ciao")

            guard let dpkg else { continue }
            var r = try shell(dpkg, ["--info", deb.path])
            XCTAssertEqual(r.0, 0, r.1)
            XCTAssertTrue(r.1.contains("com.esempio.prova"), r.1)
            r = try shell(dpkg, ["--contents", deb.path])
            XCTAssertEqual(r.0, 0, r.1)
            XCTAssertTrue(r.1.contains("root/root"), r.1)
            XCTAssertTrue(r.1.contains("file.txt"), r.1)
            let out = work.appendingPathComponent("dpkg-\(c.rawValue)")
            r = try shell(dpkg, ["--raw-extract", deb.path, out.path])
            XCTAssertEqual(r.0, 0, r.1)
            XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent(long)), Data("contenuto\n".utf8))
        }
    }

    func testDpkgIsAvailableOnCI() throws {
        guard ProcessInfo.processInfo.environment["CI"] != nil else { throw XCTSkip("solo in CI") }
        XCTAssertNotNil(dpkg, "senza dpkg-deb la verifica esterna non viene eseguita")
    }

    func testLoosePayloadAndUnpack() throws {
        try write("tema", "Tema.theme/icona.txt")
        var s = DebSource()
        s.control = DebControl(text: "Package: tema\nVersion: 1:2.0\nArchitecture: all\nMaintainer: Io\nDescription: Tema\n")
        s.payload = [work.appendingPathComponent("Tema.theme", isDirectory: true)]
        s.installPath = "/Library/Themes/"
        XCTAssertEqual(s.control.fileName, "tema_2.0_all.deb")
        let deb = work.appendingPathComponent("tema.deb")
        try DebPackage.build(s, to: deb, progress: ArchiveProgress())
        XCTAssertEqual(try DebPackage.read(deb).files.map(\.path), ["Library", "Library/Themes", "Library/Themes/Tema.theme", "Library/Themes/Tema.theme/icona.txt"])
        let out = work.appendingPathComponent("scomposto", isDirectory: true)
        try DebPackage.unpack(deb, to: out, progress: ArchiveProgress())
        XCTAssertTrue(DebPackage.isPackageFolder(out))
        // un giro completo: scomposto e ricreato resta uguale
        let again = work.appendingPathComponent("di-nuovo.deb")
        try DebPackage.build(try DebPackage.source(folder: out), to: again, progress: ArchiveProgress())
        XCTAssertEqual(try DebPackage.read(again).files.map(\.path), try DebPackage.read(deb).files.map(\.path))
    }

    func testAbsoluteLinksSurviveUnpack() throws {
        let deb = work.appendingPathComponent("link.deb")
        try DebPackage.build(try DebPackage.source(folder: try makeFolder()), to: deb, progress: ArchiveProgress())
        let out = work.appendingPathComponent("fuori", isDirectory: true)
        try DebPackage.unpack(deb, to: out, progress: ArchiveProgress())
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: out.appendingPathComponent("usr/bin/assoluto").path), "/usr/bin/ciao")
    }

    func testInvalidControl() throws {
        var s = DebSource()
        s.control = DebControl(text: "Package: con spazio\nVersion: abc\n")
        XCTAssertEqual(s.control.problems.count, 5)
        let deb = work.appendingPathComponent("no.deb")
        XCTAssertThrowsError(try DebPackage.build(s, to: deb, progress: ArchiveProgress()))
        XCTAssertFalse(fm.fileExists(atPath: deb.path))
        s.control = DebControl(text: "Package: ok\nVersion: 1\nArchitecture: all\nMaintainer: Io\nDescription: x\n")
        s.installPath = "/usr/../../x"
        XCTAssertThrowsError(try DebPackage.build(s, to: deb, progress: ArchiveProgress()))
        XCTAssertThrowsError(try DebPackage.source(folder: work))
    }
}
