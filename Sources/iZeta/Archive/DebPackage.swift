import Foundation
import CryptoKit

/// File "control" di un pacchetto Debian: campi ordinati, con valori anche su più righe.
struct DebControl: Equatable {
    struct Field: Equatable { var name: String; var value: String }
    var fields: [Field] = []

    init() {}

    init(text: String) {
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                // una riga vuota chiude il paragrafo: dopo non può esserci altro
                if fields.isEmpty { continue } else { break }
            }
            if line.hasPrefix("#") { continue }
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                guard !fields.isEmpty else { continue }
                let rest = String(line.dropFirst())
                fields[fields.count - 1].value += "\n" + (rest == "." ? "" : rest)
            } else if let c = line.firstIndex(of: ":") {
                fields.append(Field(name: line[..<c].trimmingCharacters(in: .whitespaces),
                                    value: line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)))
            }
        }
    }

    subscript(name: String) -> String {
        get { fields.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value ?? "" }
        set {
            let i = fields.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            if newValue.isEmpty { if let i { fields.remove(at: i) } }
            else if let i { fields[i].value = newValue }
            else { fields.append(Field(name: name, value: newValue)) }
        }
    }

    /// Testo pronto per il pacchetto: righe successive rientrate, righe vuote scritte come " .".
    var text: String {
        fields.filter { !$0.value.isEmpty }.map { f in
            let lines = f.value.components(separatedBy: "\n")
            return "\(f.name): \(lines[0])" + lines.dropFirst().map { "\n " + ($0.trimmingCharacters(in: .whitespaces).isEmpty ? "." : $0) }.joined()
        }.joined(separator: "\n") + "\n"
    }

    /// Motivi per cui dpkg rifiuterebbe il pacchetto.
    var problems: [String] {
        func matches(_ s: String, _ regex: String) -> Bool { s.range(of: regex, options: .regularExpression) != nil }
        var out: [String] = []
        if !matches(self["Package"], #"^[A-Za-z0-9][A-Za-z0-9+._-]+$"#) {
            out.append("Package: servono almeno due caratteri tra lettere, numeri e + - . _")
        }
        if !matches(self["Version"], #"^([0-9]+:)?[0-9][A-Za-z0-9.+~:-]*$"#) {
            out.append("Version: deve iniziare con un numero, per esempio 1.0.0")
        }
        if !matches(self["Architecture"], #"^[a-z0-9][a-z0-9-]*$"#) {
            out.append("Architecture: per esempio iphoneos-arm, iphoneos-arm64 o all")
        }
        for f in fields where !matches(f.name, #"^[A-Za-z0-9][A-Za-z0-9_-]*$"#) { out.append("Campo «\(f.name)» non valido") }
        if self["Description"].isEmpty { out.append("Description: manca la descrizione") }
        if self["Maintainer"].isEmpty { out.append("Maintainer: manca il responsabile") }
        return out
    }

    /// Nome consigliato: pacchetto_versione_architettura.deb (senza l'epoca della versione).
    var fileName: String {
        let version = self["Version"].split(separator: ":").last.map(String.init) ?? "1.0"
        return "\(self["Package"])_\(version)_\(self["Architecture"]).deb".replacingOccurrences(of: "/", with: "-")
    }
}

/// Che cosa entra nel pacchetto.
struct DebSource {
    var control = DebControl()
    /// Script e altri file di DEBIAN (postinst, prerm, conffiles…), escluso "control".
    var controlFiles: [URL] = []
    /// Elementi da installare e cartella di destinazione sul dispositivo.
    var payload: [URL] = []
    var installPath = "/"
}

struct DebOptions {
    enum Compression: String, CaseIterable, Identifiable {
        case gzip, xz, zstd, none
        var id: String { rawValue }
        var label: String {
            switch self {
            case .gzip: return "GZip (compatibile con tutti)"
            case .xz: return "XZ (più piccolo)"
            case .zstd: return "Zstandard (dpkg recenti)"
            case .none: return "Nessuna"
            }
        }
        var member: String {
            switch self {
            case .gzip: return "data.tar.gz"
            case .xz: return "data.tar.xz"
            case .zstd: return "data.tar.zst"
            case .none: return "data.tar"
            }
        }
        var format: ArchiveFormat? {
            switch self {
            case .gzip: return .gzip
            case .xz: return .xz
            case .zstd: return .zstd
            case .none: return nil
            }
        }
    }

    var compression = Compression.gzip
    var level = CompressionLevel.normal
    /// Rende eseguibili programmi e script che hanno perso il permesso (succede copiandoli da altre app).
    var fixPermissions = true
    var excludeSystemFiles = true
    var writeChecksums = true
}

/// Creazione, lettura e scomposizione dei pacchetti .deb (come `dpkg-deb --build`, `--info` e `--raw-extract`).
enum DebPackage {
    static let controlFolder = "DEBIAN"
    static let scripts: Set<String> = ["preinst", "postinst", "prerm", "postrm", "extrainst_", "config"]

    /// Vero se la cartella ha già la struttura di un pacchetto (DEBIAN/control).
    static func isPackageFolder(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(controlFolder).appendingPathComponent("control").path)
    }

    /// Contenuto di una cartella con DEBIAN/control: tutto il resto è ciò che verrà installato in "/".
    static func source(folder: URL) throws -> DebSource {
        let fm = FileManager.default
        let meta = folder.appendingPathComponent(controlFolder, isDirectory: true)
        guard let data = try? Data(contentsOf: meta.appendingPathComponent("control")) else {
            throw ArchiveError.io("Manca il file DEBIAN/control in «\(folder.lastPathComponent)».")
        }
        var s = DebSource()
        s.control = DebControl(text: String(decoding: data, as: UTF8.self))
        s.controlFiles = try fm.contentsOfDirectory(at: meta, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != "control" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        s.payload = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != controlFolder }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        return s
    }

    private struct Item {
        enum Kind { case directory, file, link(String) }
        let url: URL?
        /// Percorso senza "./" iniziale.
        let path: String
        let kind: Kind
        let mode: UInt16
        let modified: Date
        let size: Int64
    }

    // MARK: Creazione

    /// Crea il pacchetto e lo rilegge per verificarlo. Restituisce il "control" scritto.
    @discardableResult
    static func build(_ source: DebSource, to destination: URL, options: DebOptions = DebOptions(),
                      progress: ArchiveProgress) throws -> DebControl {
        let problems = source.control.problems
        guard problems.isEmpty else { throw ArchiveError.io(problems.joined(separator: "\n")) }
        let fm = FileManager.default
        let work = Workspace.temp.appendingPathComponent("deb-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let items = try collect(source, options: options)
        let total = Double(max(1, items.reduce(Int64(0)) { $0 + $1.size }))

        // data.tar
        let dataTar = work.appendingPathComponent("data.tar")
        var sums = ""
        var done: Int64 = 0
        let packing = progress.portion(0, 0.45)
        let w = try TarWriter(url: dataTar, style: .debian)
        try w.addDirectory(name: "./", modified: items.map(\.modified).max() ?? Date())
        for it in items {
            try progress.check()
            packing.update(Double(done) / total, it.path)
            switch it.kind {
            case .directory: try w.addDirectory(name: "./" + it.path, modified: it.modified, mode: it.mode)
            case .link(let target): try w.addSymlink(name: "./" + it.path, target: target, modified: it.modified)
            case .file:
                guard let url = it.url else { continue }
                try w.addFile(at: url, name: "./" + it.path, mode: it.mode, progress: progress) { n in
                    done += Int64(n)
                    packing.update(Double(done) / total)
                }
                if options.writeChecksums { sums += "\(try md5(of: url))  \(it.path)\n" }
            }
        }
        try w.finish()
        let dataMember = work.appendingPathComponent(options.compression.member)
        if let f = options.compression.format {
            try StreamCodecs.compress(f, from: dataTar, to: dataMember, level: options.level, progress: progress.portion(0.45, 0.85))
        }

        // control.tar.gz: sempre GZip, letto da qualunque versione di dpkg
        var control = source.control
        // dimensione installata in KiB, arrotondata per eccesso file per file; una voce per cartelle e collegamenti
        control["Installed-Size"] = String(items.reduce(Int64(0)) { sum, it in
            if case .file = it.kind { return sum + (it.size + 1023) / 1024 }
            return sum + 1
        })
        let controlTar = work.appendingPathComponent("control.tar")
        let c = try TarWriter(url: controlTar, style: .debian)
        let now = Date()
        try c.addDirectory(name: "./", modified: now)
        var generated: [(String, Data)] = [("control", Data(control.text.utf8))]
        if options.writeChecksums && !sums.isEmpty { generated.append(("md5sums", Data(sums.utf8))) }
        for (name, data) in generated {
            let u = work.appendingPathComponent("generato-" + name)
            try data.write(to: u)
            try c.addFile(at: u, name: "./" + name, mode: 0o644, progress: progress) { _ in }
        }
        for u in source.controlFiles {
            let name = u.lastPathComponent
            if generated.contains(where: { $0.0 == name }) || (options.excludeSystemFiles && ArchiveCreator.isSystemJunk(name)) { continue }
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            guard !isDir else { throw ArchiveError.io("DEBIAN/\(name) è una cartella: dpkg accetta solo file.") }
            try c.addFile(at: u, name: "./" + name, mode: scripts.contains(name) ? 0o755 : 0o644, progress: progress) { _ in }
        }
        try c.finish()
        let controlMember = work.appendingPathComponent("control.tar.gz")
        try StreamCodecs.compress(.gzip, from: controlTar, to: controlMember, level: .best, progress: progress.portion(0.85, 0.87))

        // contenitore ar
        let version = work.appendingPathComponent("debian-binary")
        try Data("2.0\n".utf8).write(to: version)
        let output = work.appendingPathComponent("pacchetto.deb")
        try writeAR([("debian-binary", version), ("control.tar.gz", controlMember), (options.compression.member, dataMember)],
                    to: output, progress: progress.portion(0.87, 0.93))

        // rilettura completa prima di consegnare il file
        let check = try read(output)
        guard check.control == DebControl(text: control.text), check.files.count == items.count else {
            throw ArchiveError.corrupted("la verifica del pacchetto creato non è riuscita")
        }
        try progress.check()
        try fm.moveItem(at: output, to: destination)
        progress.update(1)
        return control
    }

    /// Elenco ordinato degli elementi da installare, cartelle superiori comprese.
    private static func collect(_ source: DebSource, options: DebOptions) throws -> [Item] {
        let fm = FileManager.default
        guard ArchiveService.isSafeRelative(String(source.installPath.drop { $0 == "/" })) else {
            throw ArchiveError.io("La cartella di installazione non può contenere «..».")
        }
        let base = ArchiveEntry.normalize(source.installPath)
        var items: [Item] = []
        var walked = ""
        for part in base.split(separator: "/") {
            walked += (walked.isEmpty ? "" : "/") + part
            items.append(Item(url: nil, path: walked, kind: .directory, mode: 0o755, modified: Date(), size: 0))
        }

        func add(_ url: URL, _ path: String) throws {
            let name = url.lastPathComponent
            if options.excludeSystemFiles && ArchiveCreator.isSystemJunk(name) { return }
            // attributesOfItem non segue i collegamenti simbolici
            let a = try fm.attributesOfItem(atPath: url.path)
            var mode = UInt16(truncatingIfNeeded: (a[.posixPermissions] as? NSNumber)?.intValue ?? 0o644) & 0o7777
            let modified = a[.modificationDate] as? Date ?? Date()
            switch a[.type] as? FileAttributeType ?? .typeUnknown {
            case .typeSymbolicLink:
                let target = try fm.destinationOfSymbolicLink(atPath: url.path)
                items.append(Item(url: url, path: path, kind: .link(target), mode: 0o777, modified: modified, size: 0))
            case .typeDirectory:
                if options.fixPermissions { mode |= 0o755 }
                items.append(Item(url: url, path: path, kind: .directory, mode: mode, modified: modified, size: 0))
                for child in try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                    .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    try add(child, path + "/" + child.lastPathComponent)
                }
            case .typeRegular:
                if options.fixPermissions { mode |= isProgram(url) ? 0o755 : 0o644 }
                items.append(Item(url: url, path: path, kind: .file, mode: mode, modified: modified,
                                  size: (a[.size] as? NSNumber)?.int64Value ?? 0))
            default: return
            }
        }
        for u in source.payload { try add(u, (base.isEmpty ? "" : base + "/") + u.lastPathComponent) }
        return items
    }

    /// Programmi Mach-O o ELF e script con "#!": vanno installati come eseguibili.
    static func isProgram(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let b = [UInt8]((try? h.read(upToCount: 4)) ?? Data())
        if b.count >= 2, b[0] == 0x23, b[1] == 0x21 { return true }
        guard b.count == 4 else { return false }
        let magics: [[UInt8]] = [[0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE], [0xCA, 0xFE, 0xBA, 0xBE], [0xCA, 0xFE, 0xBA, 0xBF],
                                 [0x7F, 0x45, 0x4C, 0x46]]
        return magics.contains(b)
    }

    private static func md5(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var md5 = Insecure.MD5()
        while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { md5.update(data: d) }
        return md5.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func writeAR(_ members: [(String, URL)], to url: URL, progress: ArchiveProgress) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        try out.write(contentsOf: Data("!<arch>\n".utf8))
        func field(_ s: String, _ width: Int) -> String { s.padding(toLength: width, withPad: " ", startingAt: 0) }
        for (i, (name, file)) in members.enumerated() {
            let input = try RandomAccessFile(url: file)
            guard input.size <= 9_999_999_999 else { throw ArchiveError.unsupported("pacchetto DEB oltre 10 GB") }
            let head = field(name, 16) + field(String(Int(Date().timeIntervalSince1970)), 12) + field("0", 6) + field("0", 6)
                + field("100644", 8) + field(String(input.size), 10) + "`\n"
            try out.write(contentsOf: Data(head.utf8))
            try input.handle.seek(toOffset: 0)
            while let d = try input.handle.read(upToCount: 1 << 20), !d.isEmpty {
                try progress.check()
                try out.write(contentsOf: d)
            }
            if input.size % 2 == 1 { try out.write(contentsOf: Data([0x0A])) }
            progress.update(Double(i + 1) / Double(members.count))
        }
    }

    // MARK: Lettura

    struct Info {
        var control = DebControl()
        /// Script e altri file di controllo con il loro testo.
        var controlFiles: [(name: String, text: String)] = []
        /// Contenuto da installare (senza la cartella radice).
        var files: [ArchiveEntry] = []
        var dataMember = ""
    }

    static func isPackage(_ url: URL) -> Bool { ["deb", "udeb", "ipk"].contains(url.pathExtension.lowercased()) }

    /// Apre le due parti di un pacchetto. `folder` conserva i file temporanei finché servono i lettori.
    private static func open(_ url: URL, in folder: URL) throws -> (control: ArchiveReader, data: ArchiveReader, member: String) {
        let ar = try ARReader(url: url)
        func part(_ prefix: String) throws -> (ArchiveReader, String) {
            guard let e = ar.entries.first(where: { $0.path == prefix || $0.path.hasPrefix(prefix + ".") }) else {
                throw ArchiveError.corrupted("manca \(prefix) nel pacchetto")
            }
            let u = folder.appendingPathComponent(e.name)
            FileManager.default.createFile(atPath: u.path, contents: nil)
            let h = try FileHandle(forWritingTo: u)
            defer { try? h.close() }
            try ar.read(e, password: nil, progress: ArchiveProgress()) { try h.write(contentsOf: $0) }
            return (try ArchiveService.open(u), e.name)
        }
        let c = try part("control.tar"), d = try part("data.tar")
        return (c.0, d.0, d.1)
    }

    private static func scratch() throws -> URL {
        let u = Workspace.temp.appendingPathComponent("deb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func read(_ url: URL) throws -> Info {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let parts = try open(url, in: folder)
        var info = Info()
        info.dataMember = parts.member
        info.files = parts.data.entries
        for e in parts.control.entries where !e.isDirectory {
            let text = String(decoding: try parts.control.data(of: e, password: nil, limit: 32 << 20), as: UTF8.self)
            if e.path == "control" { info.control = DebControl(text: text) } else { info.controlFiles.append((e.path, text)) }
        }
        guard !info.control.fields.isEmpty else { throw ArchiveError.corrupted("manca il file control") }
        return info
    }

    /// Scompone il pacchetto in una cartella modificabile, pronta per essere ricreata (DEBIAN + file).
    static func unpack(_ url: URL, to folder: URL, progress: ArchiveProgress) throws {
        let fm = FileManager.default
        let temp = try scratch()
        defer { try? fm.removeItem(at: temp) }
        let parts = try open(url, in: temp)
        do {
            _ = try ArchiveService.extract(parts.data, to: folder, password: nil, overwrite: .replace, continueOnError: false,
                                               progress: progress.portion(0, 0.95))
            // i collegamenti assoluti sono normali in un pacchetto: si creano per ultimi, quando non
            // possono più deviare la scrittura di altri file
            for e in parts.data.entries where e.isSymlink && ArchiveService.isSafeRelative(e.path) {
                let u = folder.appendingPathComponent(e.path)
                if (try? fm.destinationOfSymbolicLink(atPath: u.path)) == nil, let target = e.linkTarget,
                   CanonicalPath.relative(u.deletingLastPathComponent(), to: folder) != nil {
                    try? fm.createSymbolicLink(atPath: u.path, withDestinationPath: target)
                }
            }
            _ = try ArchiveService.extract(parts.control, to: folder.appendingPathComponent(controlFolder, isDirectory: true), password: nil,
                                           overwrite: .replace, continueOnError: false, progress: progress.portion(0.95, 1))
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }
}
