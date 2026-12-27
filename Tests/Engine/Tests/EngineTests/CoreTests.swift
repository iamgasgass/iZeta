import XCTest
@testable import Engine

/// Permessi, collegamenti, rinomina, ricerca, plist, SQLite, esadecimale, Mach-O, sintassi.
final class CoreTests: XCTestCase {
    private var work: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        work = fm.temporaryDirectory.appendingPathComponent("core-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: work) }

    @discardableResult private func write(_ text: String, _ path: String) throws -> URL {
        let u = work.appendingPathComponent(path)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: u)
        return u
    }

    private func text(_ path: String) -> String? { try? String(contentsOf: work.appendingPathComponent(path), encoding: .utf8) }

    func testPermissions() throws {
        XCTAssertEqual(FileMode(mode: 0o755).symbolic, "rwxr-xr-x")
        XCTAssertEqual(FileMode(mode: 0o4755).symbolic, "rwsr-xr-x")
        XCTAssertEqual(FileMode(mode: 0o1666).symbolic, "rw-rw-rwT")
        XCTAssertEqual(FileMode(octal: "644")?.octal, "644")
        XCTAssertNil(FileMode(octal: "888"))
        let f = try write("x", "a/b/c.txt")
        XCTAssertEqual(try FileMode.apply(FileMode(mode: 0o640), to: work.appendingPathComponent("a"), recursive: true), 3)
        XCTAssertEqual(FileMode.of(f)?.octal, "640")
        XCTAssertEqual(FileMode.of(work.appendingPathComponent("a/b"))?.octal, "750")
    }

    func testSymlinks() throws {
        let f = try write("ciao", "uno/due/file.txt")
        try fm.createDirectory(at: work.appendingPathComponent("tre"), withIntermediateDirectories: true)
        let l = try Symlinks.create(to: f, in: work.appendingPathComponent("tre"))
        XCTAssertEqual(Symlinks.target(of: l), "../uno/due/file.txt")
        XCTAssertEqual(text("tre/file.txt"), "ciao")
        let same = try Symlinks.create(to: f, in: work.appendingPathComponent("uno/due"), name: "alias.txt")
        XCTAssertEqual(Symlinks.target(of: same), "file.txt")
        let up = try Symlinks.create(to: work.appendingPathComponent("uno"), in: work.appendingPathComponent("uno/due"))
        XCTAssertEqual(CanonicalPath.of(up), CanonicalPath.of(work.appendingPathComponent("uno")))
    }

    func testBatchRename() throws {
        let urls = try ["IMG_1.JPG", "IMG_2.JPG", "nota"].map { try write($0, $0) }
        var r = BatchRename()
        r.find = "img_"; r.replacement = "Foto "; r.letterCase = .lower; r.newExtension = "jpeg"
        XCTAssertEqual(try r.plan(Array(urls.prefix(2))).map { $0.to.lastPathComponent }, ["foto 1.jpeg", "foto 2.jpeg"])
        r = BatchRename(); r.newName = "Vacanza"
        XCTAssertThrowsError(try r.plan(Array(urls.prefix(2))))
        r.numbering = true; r.digits = 3; r.firstNumber = 9
        XCTAssertEqual(try r.plan(Array(urls.prefix(2))).map { $0.to.lastPathComponent }, ["Vacanza 009.JPG", "Vacanza 010.JPG"])
        r = BatchRename(); r.find = #"^IMG_(\d)$"#; r.replacement = "$1-x"; r.isRegex = true
        try BatchRename.perform(try r.plan(urls))
        XCTAssertEqual(text("1-x.JPG"), "IMG_1.JPG")
        XCTAssertEqual(text("nota"), "nota")
        // scambio di nomi
        let a = try write("A", "a"), b = try write("B", "b")
        try BatchRename.perform([(a, b), (b, a)])
        XCTAssertEqual(text("a"), "B")
        XCTAssertEqual(text("b"), "A")
        r = BatchRename(); r.find = "a"; r.replacement = "nota"
        XCTAssertThrowsError(try r.plan([a]))
    }

    func testSearch() throws {
        try write("prima riga\nla Parola cercata\n", "d/uno.txt")
        try write(String(repeating: "riempitivo\n", count: 200_000) + "in fondo c'è la parola", "d/lungo.log")
        try write("parola\0binaria", "d/bin.dat")
        try write("niente", "d/parola.txt")
        try "ecco la parola".data(using: .utf16)!.write(to: work.appendingPathComponent("d/sedici.txt"))
        func names(_ s: FileSearch) throws -> [String] {
            var out: [String] = []
            try s.run(in: work) { out.append($0.url.lastPathComponent) }
            return out.sorted()
        }
        var s = FileSearch(); s.content = "parola"
        XCTAssertEqual(try names(s), ["lungo.log", "sedici.txt", "uno.txt"])
        s.matchCase = true
        XCTAssertEqual(try names(s), ["lungo.log", "sedici.txt"])
        s = FileSearch(); s.name = "parola"
        XCTAssertEqual(try names(s), ["parola.txt"])
        s = FileSearch(); s.minSize = 1_000_000
        XCTAssertEqual(try names(s), ["lungo.log"])
        s = FileSearch(); s.extensions = ["txt"]; s.name = "^u"; s.useRegex = true
        XCTAssertEqual(try names(s), ["uno.txt"])
        s = FileSearch(); s.name = "("; s.useRegex = true
        XCTAssertThrowsError(try names(s))
    }

    func testDiskUsage() throws {
        try write(String(repeating: "x", count: 100_000), "grande/a.bin")
        try write("x", "piccolo.txt")
        let c = DiskUsageNode.children(of: work)
        XCTAssertEqual(c.map(\.url.lastPathComponent), ["grande", "piccolo.txt"])
        XCTAssertGreaterThanOrEqual(c[0].bytes, 100_000)
        XCTAssertEqual(DiskUsageNode.largestFiles(in: work, count: 1).first?.url.lastPathComponent, "a.bin")
    }

    func testTransferConflicts() throws {
        try write("nuovo", "da/x/uno"); try write("nuovo", "da/x/due")
        try write("vecchio", "a/x/uno"); try write("vecchio", "a/x/tre")
        let src = work.appendingPathComponent("da/x"), dir = work.appendingPathComponent("a")
        XCTAssertTrue(Transfer.conflicts(src, in: dir))
        let dst = dir.appendingPathComponent("x"), p = ArchiveProgress()
        XCTAssertNil(try Transfer.perform(TransferItem(source: src, destination: dst, choice: .skip), move: false, progress: p))
        XCTAssertEqual(try Transfer.perform(TransferItem(source: src, destination: dst, choice: .keepBoth), move: false, progress: p)?.lastPathComponent, "x 2")
        _ = try Transfer.perform(TransferItem(source: src, destination: dst, choice: .merge), move: false, progress: p)
        XCTAssertEqual(text("a/x/uno"), "nuovo"); XCTAssertEqual(text("a/x/tre"), "vecchio"); XCTAssertEqual(text("a/x/due"), "nuovo")
        _ = try Transfer.perform(TransferItem(source: src, destination: dst, choice: .replace), move: true, progress: p)
        XCTAssertNil(text("a/x/tre")); XCTAssertNil(text("da/x/uno")); XCTAssertEqual(text("a/x/due"), "nuovo")
        XCTAssertThrowsError(try Transfer.perform(TransferItem(source: dir, destination: dst.appendingPathComponent("a")), move: true, progress: p))
        // sostituire una cartella con un file che sta al suo interno cancellerebbe tutto
        try write("dentro", "a/x/x")
        XCTAssertThrowsError(try Transfer.perform(TransferItem(source: dst.appendingPathComponent("x"), destination: dst, choice: .replace), move: true, progress: p))
        XCTAssertEqual(text("a/x/x"), "dentro")
    }

    func testPlist() throws {
        let obj: [String: Any] = ["nome": "iZeta", "numero": 3, "vero": true, "decimale": 1.5, "data": Date(timeIntervalSince1970: 1000),
                                  "dati": Data([1, 2, 255]), "lista": ["a", ["b": 1]]]
        for (f, own) in [(PropertyListSerialization.PropertyListFormat.xml, PlistDocument.Format.xml), (.binary, .binary)] {
            var d = try PlistDocument(data: try PropertyListSerialization.data(fromPropertyList: obj, format: f, options: 0))
            XCTAssertEqual(d.format, own)
            guard case .dictionary(let e) = d.root else { return XCTFail() }
            XCTAssertEqual(e.first { $0.key == "vero" }?.value, .bool(true))
            XCTAssertEqual(e.first { $0.key == "numero" }?.value, .integer(3))
            let list = e.firstIndex { $0.key == "lista" }!
            d.root.update(at: [list, 1, 0]) { $0 = .integer(42) }
            d.root.update(at: [list]) { $0.append(.string("fine")) }
            XCTAssertTrue(d.root.renameKey(at: list, to: "elenco"))
            XCTAssertFalse(d.root.renameKey(at: list, to: "nome"))
            let back = try PropertyListSerialization.propertyList(from: try d.data(), format: nil) as! [String: Any]
            let a = back["elenco"] as! [Any]
            XCTAssertEqual((a[1] as! [String: Int])["b"], 42)
            XCTAssertEqual(a[2] as? String, "fine")
            XCTAssertEqual(back["dati"] as? Data, Data([1, 2, 255]))
        }
        XCTAssertEqual(try PlistDocument(data: Data("{}".utf8)).format, .json)
        var j = try PlistDocument(data: Data(#"{"a": [1, null, true]}"#.utf8))
        XCTAssertEqual(j.root.value(at: [0, 1]), .null)
        j.root.update(at: [0]) { $0.remove(at: 1) }
        XCTAssertEqual(try PlistDocument(data: try j.data()).root.value(at: [0])?.childCount, 2)
        let signed = Data([0x30, 0x80]) + (try PropertyListSerialization.data(fromPropertyList: ["Name": "x"], format: .xml, options: 0)) + Data([0, 1])
        XCTAssertTrue(try PlistDocument(data: signed).readOnly)
        XCTAssertThrowsError(try PlistDocument(data: Data([0, 1, 2, 3])))
        XCTAssertEqual(PlistValue.parse("ff 0A", as: .data), .data(Data([255, 10])))
        XCTAssertNil(PlistValue.parse("abc", as: .integer))
    }

    func testSQLite() throws {
        let u = work.appendingPathComponent("prova.db")
        fm.createFile(atPath: u.path, contents: nil)
        let db = try SQLiteDatabase(url: u)
        _ = try db.query("CREATE TABLE \"gente \"\"x\"\"\" (nome TEXT, eta INTEGER, foto BLOB); CREATE VIEW v AS SELECT 1 AS uno; CREATE TABLE senza (k TEXT PRIMARY KEY) WITHOUT ROWID; -- fine")
        let tables = try db.tables()
        XCTAssertEqual(tables.map(\.name), ["gente \"x\"", "senza", "v"])
        let t = tables[0]
        for i in 0..<25 { try db.insert(t, values: [("nome", .text("nome_\(i)")), ("eta", .integer(Int64(i))), ("foto", .blob(Data([UInt8(i)])))]) }
        XCTAssertEqual(try db.count(t), 25)
        XCTAssertEqual(try db.count(t, filter: "nome_2"), 6)
        XCTAssertEqual(try db.count(t, filter: "nome%"), 0)
        var r = try db.rows(t, orderBy: "eta", ascending: false, offset: 0, limit: 2)
        XCTAssertEqual(r.columns, ["nome", "eta", "foto"])
        XCTAssertEqual(r.rows[0].values, [.text("nome_24"), .integer(24), .blob(Data([24]))])
        try db.update(t, row: try XCTUnwrap(r.rows[0].id), column: "nome", to: .text("è cambiato'"))
        try db.delete(t, rows: [try XCTUnwrap(r.rows[1].id)])
        r = try db.rows(t, orderBy: "eta", ascending: false, offset: 0, limit: 2)
        XCTAssertEqual(r.rows.map { $0.values[1] }, [.integer(24), .integer(22)])
        XCTAssertEqual(r.rows[0].values[0].text, "è cambiato'")
        try db.insert(tables[1], values: [("k", .text("a"))])
        XCTAssertNil(try db.rows(tables[1], offset: 0, limit: 5).rows[0].id)
        XCTAssertThrowsError(try db.query("SELECT * FROM inesistente"))
        XCTAssertEqual(SQLiteDatabase.csv(try db.query("SELECT 'a,b' AS x, 'c\"d' AS y, NULL")).components(separatedBy: "\r\n")[1], "\"a,b\",\"c\"\"d\",")
        XCTAssertTrue(SQLiteDatabase.isDatabase(u))
        XCTAssertThrowsError(try SQLiteDatabase(url: try write(String(repeating: "non un database ", count: 100), "x.db")))
    }

    func testHex() throws {
        let u = work.appendingPathComponent("h.bin")
        var bytes = [UInt8](repeating: 0, count: 3 << 20)
        // a cavallo di due blocchi di lettura
        let at = (1 << 20) - 2
        bytes.replaceSubrange(at..<(at + 4), with: Array("CiAo".utf8))
        try Data(bytes).write(to: u)
        let h = try HexDocument(url: u)
        XCTAssertEqual(try h.find(Array("CiAo".utf8)), UInt64(at))
        XCTAssertNil(try h.find(Array("ciao".utf8)))
        XCTAssertEqual(try h.find(Array("ciao".utf8), from: UInt64(at + 1), foldCase: true), UInt64(at))
        try h.write([1, 2, 3], at: 0)
        try h.write([9], at: 1)
        XCTAssertEqual(try h.bytes(at: 0, count: 4), [1, 9, 3, 0])
        h.undo()
        XCTAssertEqual(try h.bytes(at: 0, count: 4), [1, 2, 3, 0])
        try h.write([7], at: UInt64(bytes.count - 1))
        XCTAssertThrowsError(try h.write([1, 1], at: UInt64(bytes.count - 1)))
        try h.save()
        XCTAssertFalse(h.isModified)
        let d = try Data(contentsOf: u)
        XCTAssertEqual(d.count, bytes.count)
        XCTAssertEqual([d[0], d[1], d[2], d[3], d[d.count - 1]], [1, 2, 3, 0, 7])
        XCTAssertEqual(HexDocument.parseHex("0xDE ad,BE EF"), [0xDE, 0xAD, 0xBE, 0xEF])
        XCTAssertNil(HexDocument.parseHex("ABC"))
        let s = try HexDocument.strings(in: try write("\u{1}ab\u{1}stringa lunga\u{2}fine", "s.bin"))
        XCTAssertEqual(s.map(\.text), ["stringa lunga"])
        XCTAssertEqual(s.first?.offset, 4)
    }

    func testMachO() throws {
        let ls = URL(fileURLWithPath: "/bin/ls")
        XCTAssertTrue(MachOInfo.isMachO(ls))
        let i = try MachOInfo(url: ls)
        XCTAssertTrue(i.isFat)
        let arm = try XCTUnwrap(i.slices.first { $0.architecture.hasPrefix("arm64") })
        XCTAssertEqual(arm.type, "Eseguibile")
        XCTAssertEqual(arm.platform, "macOS")
        XCTAssertTrue(arm.libraries.contains { $0.contains("libSystem") })
        XCTAssertEqual(arm.signingIdentifier, "com.apple.ls")
        XCTAssertEqual(arm.uuid.count, 36)
        XCTAssertFalse(MachOInfo.isMachO(try write("cafe babe non è", "x")))
    }

    func testSyntax() {
        let h = SyntaxHighlighter(language: .swift)
        let text = "let a = \"// no\" // sì \"x\"\nfunc prova() { return 12 }"
        let t = h.tokens(in: text).map { ((text as NSString).substring(with: $0.0), $0.1) }
        XCTAssertTrue(t.contains { $0 == ("let", .keyword) })
        XCTAssertTrue(t.contains { $0 == ("\"// no\"", .string) })
        XCTAssertTrue(t.contains { $0 == ("// sì \"x\"", .comment) })
        XCTAssertTrue(t.contains { $0 == ("12", .number) })
        XCTAssertTrue(t.contains { $0 == ("prova", .function) })
        let j = "{\"k\": \"v\", \"n\": true}"
        let jt = SyntaxHighlighter(language: .json).tokens(in: j).map { ((j as NSString).substring(with: $0.0), $0.1) }
        XCTAssertTrue(jt.contains { $0 == ("\"k\"", .attribute) }, "\(jt)")
        XCTAssertTrue(jt.contains { $0 == ("\"v\"", .string) }, "\(jt)")
        XCTAssertTrue(SyntaxHighlighter(language: .plain).tokens(in: text).isEmpty)
    }

    func testAssetCatalog() throws {
        // un catalogo vero, creato con gli strumenti di Xcode
        let set = work.appendingPathComponent("A.xcassets/Prova.colorset")
        try fm.createDirectory(at: set, withIntermediateDirectories: true)
        try write(#"{"info":{"author":"xcode","version":1}}"#, "A.xcassets/Contents.json")
        try write(#"{"colors":[{"idiom":"universal","color":{"color-space":"srgb","components":{"red":"1","green":"0","blue":"0","alpha":"1"}}}],"info":{"author":"xcode","version":1}}"#,
                  "A.xcassets/Prova.colorset/Contents.json")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["actool", work.appendingPathComponent("A.xcassets").path, "--compile", work.path, "--platform", "macosx", "--minimum-deployment-target", "14.0"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        let car = work.appendingPathComponent("Assets.car")
        guard fm.fileExists(atPath: car.path) else { throw XCTSkip("actool non disponibile") }
        XCTAssertEqual(try AssetCatalogNames.read(car), ["Prova"])
        XCTAssertThrowsError(try AssetCatalogNames.read(try write("BOMStore", "finto.car")))
    }

    func testMarkdown() {
        let text = "# Uno #\r\nriga\nseguito  \ncapo\n\nDue\n---\n- a\n  continua\n  - b\n- [x] c\n2) d\n> q\n> r\n```swift\n# no\n```\n| A | B |\n|---|:-:|\n| 1 |\n***\n#hashtag"
        XCTAssertEqual(MarkdownBlock.parse(text), [
            .heading(level: 1, text: "Uno"), .paragraph("riga seguito\ncapo"), .heading(level: 2, text: "Due"),
            .item(indent: 0, marker: "•", text: "a continua"), .item(indent: 1, marker: "•", text: "b"), .item(indent: 0, marker: "☑", text: "c"),
            .item(indent: 0, marker: "2.", text: "d"), .quote("q\nr"), .code("# no"), .table([["A", "B"], ["1", ""]]), .rule, .paragraph("#hashtag"),
        ])
        XCTAssertEqual(MarkdownBlock.parse(""), [])
        XCTAssertEqual(MarkdownBlock.parse("```\nmai chiuso"), [.code("mai chiuso")])
    }
}
