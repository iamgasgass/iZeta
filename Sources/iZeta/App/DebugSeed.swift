#if DEBUG
import UIKit
import QuickLookThumbnailing

/// Solo nelle build Debug: con l'argomento di avvio `-SeedSampleFiles` crea file di esempio in
/// Documenti e scrive in `icon-diagnostics.txt` cosa restituisce iOS per le icone di ogni tipo.
/// Serve al controllo automatico nel simulatore (workflow UI Check).
enum DebugSeed {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-SeedSampleFiles") else { return }
        let docs = Workspace.documents
        let fm = FileManager.default
        for d in ["Progetti", "Foto vacanze", "Cartella vuota"] {
            try? fm.createDirectory(at: docs.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try? Data("Appunti\n".utf8).write(to: docs.appendingPathComponent("Progetti/note.txt"))
        // colori delle cartelle (stesso attributo esteso di FolderColors)
        for (d, c) in [("Progetti", "izeta"), ("Foto vacanze", "orange")] {
            let bytes = Array(c.utf8)
            _ = setxattr(docs.appendingPathComponent(d).path, "com.iamgasgass.izeta.folder-color", bytes, bytes.count, 0, 0)
        }
        try? Data("Testo di prova\n".utf8).write(to: docs.appendingPathComponent("Leggimi.txt"))
        try? Data("{\"a\": 1}".utf8).write(to: docs.appendingPathComponent("dati.json"))
        try? Data("a,b\n1,2\n".utf8).write(to: docs.appendingPathComponent("tabella.csv"))
        try? Data([0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18)).write(to: docs.appendingPathComponent("Archivio.zip"))
        // archivio vero, per la schermata del contenuto
        var o = CreateOptions()
        o.comment = "Archivio di esempio"
        try? ArchiveCreator.create(from: [docs.appendingPathComponent("Progetti"), docs.appendingPathComponent("Leggimi.txt"),
                                          docs.appendingPathComponent("dati.json")],
                                   to: docs.appendingPathComponent("Esempio.zip"), options: o, progress: ArchiveProgress())
        try? Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0, 4] + [UInt8](repeating: 0, count: 24)).write(to: docs.appendingPathComponent("Backup.7z"))
        try? Data(repeating: 0, count: 64).write(to: docs.appendingPathComponent("brano.mp3"))
        try? Data("[Interface]\n".utf8).write(to: docs.appendingPathComponent("Loopback.conf"))
        try? Data([0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18)).write(to: docs.appendingPathComponent("App.ipa"))
        try? Data([0x50, 0x4B, 0x05, 0x06] + [UInt8](repeating: 0, count: 18)).write(to: docs.appendingPathComponent("App.apk"))
        try? Data("!<arch>\n".utf8).write(to: docs.appendingPathComponent("Aggiornamento.deb"))
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300))
        let jpg = renderer.jpegData(withCompressionQuality: 0.8) { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            UIColor.systemOrange.setFill(); ctx.cgContext.fillEllipse(in: CGRect(x: 120, y: 70, width: 160, height: 160))
        }
        try? jpg.write(to: docs.appendingPathComponent("Foto.jpg"))
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).pdfData { ctx in
            ctx.beginPage()
            ("Documento PDF" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 24)])
        }
        try? pdf.write(to: docs.appendingPathComponent("Documento.pdf"))

        Task { @MainActor in
            var lines: [String] = []
            let names = ["Progetti", "Cartella vuota", "Leggimi.txt", "dati.json", "tabella.csv", "Archivio.zip",
                         "Backup.7z", "brano.mp3", "Foto.jpg", "Documento.pdf"]
            for name in names {
                let url = docs.appendingPathComponent(name)
                var parts: [String] = [name]
                for (label, type) in [("icon", QLThumbnailGenerator.Request.RepresentationTypes.icon),
                                      ("all", .all)] {
                    let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 96, height: 96),
                                                           scale: 2, representationTypes: type)
                    do {
                        let rep = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: req)
                        parts.append("QL.\(label)=\(rep.type.rawValue) \(Int(rep.uiImage.size.width))x\(Int(rep.uiImage.size.height))")
                    } catch {
                        parts.append("QL.\(label)=ERR \((error as NSError).domain)#\((error as NSError).code)")
                    }
                }
                let icons = UIDocumentInteractionController(url: url).icons
                parts.append("UIDIC=" + icons.map { "\(Int($0.size.width))x\(Int($0.size.height))" }.joined(separator: ","))
                lines.append(parts.joined(separator: " | "))
            }
            try? lines.joined(separator: "\n").write(to: docs.appendingPathComponent("icon-diagnostics.txt"),
                                                     atomically: true, encoding: .utf8)
        }
    }
}
#endif
