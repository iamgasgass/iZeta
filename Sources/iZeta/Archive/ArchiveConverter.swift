import Foundation

/// Conversione da un formato a un altro (anche per cambiare o togliere la password).
enum ArchiveConverter {
    /// Estrae in una cartella temporanea e ricrea l'archivio. Se anche un solo file non si estrae,
    /// l'operazione si ferma: il risultato è sempre completo.
    @discardableResult
    static func convert(_ reader: ArchiveReader, password: String?, to destination: URL, options: CreateOptions,
                        progress: ArchiveProgress) throws -> [URL] {
        let fm = FileManager.default
        let staging = Workspace.temp.appendingPathComponent("conversione-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let result = try ArchiveService.extract(reader, to: staging, password: password, overwrite: .keepBoth,
                                                progress: progress.portion(0, 0.45))
        if let failed = result.failures.first {
            throw ArchiveError.io("Conversione interrotta: \(result.failures.count) file non si estraggono (\(failed.0): \(failed.1)).")
        }
        if result.skipped > 0 {
            throw ArchiveError.io("Conversione interrotta: \(result.skipped) voci hanno percorsi non sicuri.")
        }
        let items = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !items.isEmpty else { throw ArchiveError.io("L'archivio non contiene file.") }
        return try ArchiveCreator.createVolumes(from: items, to: destination, options: options, progress: progress.portion(0.45, 1))
    }
}
