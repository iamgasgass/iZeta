import AppIntents
import Foundation
import UniformTypeIdentifiers

// Azioni per l'app Comandi Rapidi: lavorano su copie temporanee e non toccano la libreria.

private enum IntentFiles {
    static func folder() throws -> URL {
        let u = Workspace.temp.appendingPathComponent("comandi-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Copia su disco il file ricevuto, conservandone il nome.
    static func save(_ file: IntentFile, in folder: URL) throws -> URL {
        let name = file.filename.replacingOccurrences(of: "/", with: "-")
        let dst = FileOps.uniqueURL(folder.appendingPathComponent(name.isEmpty ? "file" : name))
        if let source = file.fileURL {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            try FileManager.default.copyItem(at: source, to: dst)
        } else {
            try file.data.write(to: dst)
        }
        return dst
    }
}

enum ShortcutFormat: String, AppEnum {
    case zip, sevenZip, tarGz, tarXz, tarZst

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Formato"
    static let caseDisplayRepresentations: [ShortcutFormat: DisplayRepresentation] = [
        .zip: "ZIP", .sevenZip: "7Z", .tarGz: "TAR.GZ", .tarXz: "TAR.XZ", .tarZst: "TAR.ZST",
    ]

    var createFormat: CreateFormat { CreateFormat(rawValue: rawValue) ?? .zip }
}

struct ExtractArchiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Estrai archivio"
    static let description: IntentDescription = IntentDescription("Estrae i file da un archivio ZIP, RAR, 7Z, TAR e altri formati.")

    @Parameter(title: "Archivio") var archive: IntentFile
    @Parameter(title: "Password") var password: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Estrai \(\.$archive)") { \.$password }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let folder = try IntentFiles.folder()
        let source = try IntentFiles.save(archive, in: folder)
        let out = folder.appendingPathComponent("contenuto", isDirectory: true)
        let (reader, found) = try ArchiveService.open(source, tryingPasswords: password.map { [$0] } ?? [])
        if reader.needsPassword && found == nil {
            throw password == nil ? ArchiveError.passwordRequired : ArchiveError.wrongPassword
        }
        let entries = reader.entries.filter { !ArchiveCreator.isJunkPath($0.path) }
        let result = try ArchiveService.extract(reader, entries: entries, to: out, password: found, overwrite: .keepBoth,
                                                continueOnError: false, progress: ArchiveProgress())
        return .result(value: result.written.map { IntentFile(fileURL: $0) })
    }
}

struct CreateArchiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Crea archivio"
    static let description: IntentDescription = IntentDescription("Comprime uno o più file in un archivio, anche con password.")

    @Parameter(title: "File") var files: [IntentFile]
    @Parameter(title: "Nome", default: "Archivio") var name: String
    @Parameter(title: "Formato", default: .zip) var format: ShortcutFormat
    @Parameter(title: "Password") var password: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Comprimi \(\.$files) in \(\.$format)") {
            \.$name
            \.$password
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let folder = try IntentFiles.folder()
        let input = folder.appendingPathComponent("file", isDirectory: true)
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        let sources = try files.map { try IntentFiles.save($0, in: input) }
        var options = CreateOptions()
        options.format = format.createFormat
        if let password, !password.isEmpty {
            // mai creare in chiaro un archivio per cui è stata chiesta una password
            guard options.format.supportsPassword else { throw ArchiveError.unsupported("password con \(options.format.label): scegli ZIP o 7Z") }
            options.password = password
        }
        let clean = name.replacingOccurrences(of: "/", with: "-")
        let dst = folder.appendingPathComponent((clean.isEmpty ? "Archivio" : clean) + "." + options.format.fileExtension)
        try ArchiveCreator.create(from: sources, to: dst, options: options, progress: ArchiveProgress())
        return .result(value: IntentFile(fileURL: dst))
    }
}

struct IZetaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ExtractArchiveIntent(), phrases: ["Estrai un archivio con \(.applicationName)"],
                    shortTitle: "Estrai archivio", systemImageName: "arrow.up.bin")
        AppShortcut(intent: CreateArchiveIntent(), phrases: ["Crea un archivio con \(.applicationName)"],
                    shortTitle: "Crea archivio", systemImageName: "archivebox")
    }
}
