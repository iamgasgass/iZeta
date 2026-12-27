import SwiftUI
import QuickLook
import VisionKit
import PDFKit

/// Visualizzatore: testo/codice modificabile, Markdown, CSV, JSON/plist formattati, esadecimale; il resto con Quick Look.
struct FileViewer: View {
    let url: URL
    var forceQuickLook = false
    @State private var mode: Mode = .auto
    @State private var sheet: FileSheet?
    @State private var asArchive = false
    @Environment(LibraryStore.self) private var library

    enum Mode: String, CaseIterable, Identifiable {
        case auto, text, hex, strings, system
        var id: String { rawValue }
        var label: String {
            switch self {
            case .auto: return "Automatica"
            case .text: return "Testo"
            case .hex: return "Esadecimale"
            case .strings: return "Testi nel file"
            case .system: return "Anteprima di iOS"
            }
        }
    }

    private var kind: FileKind { FileKind.of(url) }
    private var inLibrary: Bool { Workspace.isEditable(url) }

    /// Visualizzatore scelto guardando estensione e contenuto.
    private enum Special { case plist, database, machO, catalog, image, media, web, standard }
    @State private var special: Special?
    @State private var unsaved = false

    var body: some View {
        // contenitore sempre presente: su una vista vuota SwiftUI non avvierebbe `task`, né mostrerebbe titolo e menu
        ZStack { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Vista", selection: $mode) {
                            ForEach(Mode.allCases) { Text($0.label).tag($0) }
                        }
                        .disabled(unsaved)
                        if unsaved { Text("Salva le modifiche per cambiare vista") }
                        if ArchiveFormat.detect(url) != nil || ["exe", "run", "sfx"].contains(url.pathExtension.lowercased()) {
                            Button { asArchive = true } label: { Label("Apri come archivio", systemImage: "archivebox") }
                        }
                        Button { sheet = .share([url]) } label: { Label("Condividi", systemImage: "square.and.arrow.up") }
                        Button { sheet = .export([url]) } label: { Label("Salva in File…", systemImage: "folder.badge.plus") }
                        if !inLibrary {
                            Button(action: saveToLibrary) { Label("Salva in iZeta", systemImage: "square.and.arrow.down") }
                        }
                        if inLibrary {
                            Button { sheet = .compress([url], into: url.deletingLastPathComponent()) } label: {
                                Label("Comprimi…", systemImage: "archivebox")
                            }
                            Button { sheet = .info(url) } label: { Label("Informazioni", systemImage: "info.circle") }
                            if let link = IzetaLink.make(for: url) {
                                Button { UIPasteboard.general.url = link; library.showToast("Link copiato") } label: { Label("Copia link iZeta", systemImage: "link.circle") }
                            }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .onPreferenceChange(UnsavedChanges.self) { unsaved = $0 }
            .fileSheets($sheet)
            .navigationDestination(isPresented: $asArchive) { ArchiveView(url: url) }
            .onAppear { if inLibrary { library.noteOpened(url) } }
            .task(id: url) { special = Self.detect(url, kind) }
    }

    @ViewBuilder private var content: some View {
        switch effectiveMode {
        case .hex: HexViewer(url: url, editable: inLibrary)
        case .strings: HexStringsView(url: url)
        case .system: QuickLookView(urls: [url]).ignoresSafeArea(edges: .bottom)
        case .text: TextFileEditor(url: url, editable: inLibrary)
        case .auto:
            if forceQuickLook { QuickLookView(urls: [url]).ignoresSafeArea(edges: .bottom) }
            else if let special {
                switch special {
                case .plist: PlistEditorView(url: url, editable: inLibrary)
                case .database: SQLiteBrowserView(url: url, editable: inLibrary)
                case .machO: MachOView(url: url)
                case .catalog: AssetCatalogView(url: url)
                case .image: ImageGalleryView(url: url)
                case .media: MediaPlayerView(url: url)
                case .web: WebFileViewer(url: url)
                case .standard: standard
                }
            } else { ProgressView() }
        }
    }

    @ViewBuilder private var standard: some View {
        switch kind {
        case .text, .code, .json: TextFileEditor(url: url, editable: inLibrary)
        case .markdown: MarkdownViewer(url: url, editable: inLibrary)
        case .csv: CSVViewer(url: url)
        case .pdf: PDFViewer(url: url).ignoresSafeArea(edges: .bottom)
        default:
            if kind == .other && !QLPreviewController.canPreview(url as QLPreviewItem) { HexViewer(url: url, editable: inLibrary) }
            else { QuickLookView(urls: [url]).ignoresSafeArea(edges: .bottom) }
        }
    }

    private var effectiveMode: Mode { mode }

    private static func detect(_ url: URL, _ kind: FileKind) -> Special {
        let ext = url.pathExtension.lowercased()
        if ext == "car" { return .catalog }
        if ext == "svg" || kind == .web { return .web }
        switch kind {
        case .plist: return .plist
        case .image: return .image
        case .video, .audio: return .media
        case .database, .other:
            if SQLiteDatabase.isDatabase(url) { return .database }
            if MachOInfo.isMachO(url) { return .machO }
            if ["qta", "caf", "amr", "opus"].contains(ext) { return .media }
            // property list con estensioni proprie (per esempio .strings binari, .sfl, .mobileconfig)
            if let h = try? FileHandle(forReadingFrom: url), let d = try? h.read(upToCount: 8), d == Data("bplist00".utf8) { return .plist }
            return .standard
        default: return .standard
        }
    }

    private func saveToLibrary() {
        if let u = try? FileOps.copy(url, into: Workspace.documents) {
            library.refresh()
            library.showToast("Salvato in iZeta: \(u.lastPathComponent)")
        }
    }
}

/// Quick Look: PDF, Office, iWork, immagini (anche RAW), video, audio, modelli 3D/AR, font, HTML…
struct QuickLookView: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        c.delegate = context.coordinator
        return c
    }

    func updateUIViewController(_ c: QLPreviewController, context: Context) {
        context.coordinator.urls = urls
        c.reloadData()
    }

    func makeCoordinator() -> Coordinator { Coordinator(urls: urls) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
        var urls: [URL]
        init(urls: [URL]) { self.urls = urls }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { urls.count }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { urls[index] as QLPreviewItem }
        // annotazioni su PDF e immagini salvate nel file originale
        func previewController(_ controller: QLPreviewController, editingModeFor previewItem: QLPreviewItem) -> QLPreviewItemEditingMode {
            .updateContents
        }
    }
}

struct PDFViewer: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.backgroundColor = .clear
        v.document = PDFDocument(url: url)
        return v
    }
    func updateUIView(_ v: PDFView, context: Context) {}
}

// MARK: Testo

enum TextDecoding {
    /// Rileva la codifica (BOM, UTF-8, UTF-16, poi Latin-1/Windows-1252).
    static func decode(_ data: Data) -> (String, String.Encoding)? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]), let s = String(data: data.dropFirst(3), encoding: .utf8) { return (s, .utf8) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let s = String(data: data, encoding: .utf16) { return (s, .utf16) }
        if let s = String(data: data, encoding: .utf8) { return (s, .utf8) }
        let sample = data.prefix(4096)
        let zeros = sample.filter { $0 == 0 }.count
        if zeros > sample.count / 10 { return nil }
        if let s = String(data: data, encoding: .windowsCP1252) { return (s, .windowsCP1252) }
        return String(data: data, encoding: .isoLatin1).map { ($0, .isoLatin1) }
    }

    static func pretty(_ data: Data, url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if ext == "json" || ext == "geojson", let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            return String(data: out, encoding: .utf8)
        }
        if ["plist", "mobileprovision", "entitlements"].contains(ext) {
            var raw = data
            // profili di provisioning: plist dentro una firma CMS
            if ext == "mobileprovision", let s = String(data: data, encoding: .isoLatin1),
               let a = s.range(of: "<?xml"), let b = s.range(of: "</plist>") {
                raw = Data(s[a.lowerBound..<b.upperBound].utf8)
            }
            if let obj = try? PropertyListSerialization.propertyList(from: raw, format: nil),
               let out = try? PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0) {
                return String(data: out, encoding: .utf8)
            }
        }
        return nil
    }
}

struct MarkdownViewer: View {
    let url: URL
    let editable: Bool
    @State private var blocks: [MarkdownBlock] = []
    @State private var showSource = false

    var body: some View {
        Group {
            if showSource {
                TextFileEditor(url: url, editable: editable)
            } else {
                GlassScreen {
                    if !blocks.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in MarkdownBlockView(block: b) }
                        }
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassSection()
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(showSource ? "Anteprima" : "Sorgente") { showSource.toggle(); if !showSource { load() } }
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        guard let d = try? Data(contentsOf: url), let s = TextDecoding.decode(d)?.0 else { return }
        blocks = MarkdownBlock.parse(s)
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(Self.inline(text)).font(.system(Self.style(level), design: .rounded, weight: .bold)).padding(.top, level < 3 ? 6 : 2)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text): Text(Self.inline(text))
        case .item(let indent, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(.secondary).monospacedDigit()
                Text(Self.inline(text))
            }
            .padding(.leading, CGFloat(indent) * 16)
        case .quote(let text):
            Text(Self.inline(text)).foregroundStyle(.secondary).padding(.leading, 14)
                .overlay(alignment: .leading) { Capsule().fill(Color.izetaAccent.opacity(0.6)).frame(width: 4) }
        case .code(let text):
            ScrollView(.horizontal) { Text(text).font(.system(.footnote, design: .monospaced)) }.glassInset()
        case .table(let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, c in
                                Text(Self.inline(c)).font(.subheadline.weight(i == 0 ? .bold : .regular)).frame(maxWidth: 260, alignment: .leading)
                            }
                        }
                        if i == 0 { Divider() }
                    }
                }
            }
        case .rule: Divider()
        }
    }

    private static func style(_ level: Int) -> Font.TextStyle {
        switch level {
        case 1: return .title
        case 2: return .title2
        case 3: return .title3
        default: return .headline
        }
    }

    private static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// Tabella per CSV/TSV (prime 2000 righe).
struct CSVViewer: View {
    let url: URL
    @State private var rows: [[String]] = []

    var body: some View {
        ZStack {
            AppGlassBackground()
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                Text(cell)
                                    .font(.system(size: 13, weight: i == 0 ? .bold : .regular, design: .rounded))
                                    .lineLimit(3)
                                    .frame(minWidth: 80, maxWidth: 260, alignment: .leading)
                                    .padding(.horizontal, 10).padding(.vertical, 7)
                                    .background(i % 2 == 0 ? Color.glassLine.opacity(0.05) : .clear)
                                    .overlay(Rectangle().stroke(Color.glassLine.opacity(0.08), lineWidth: 0.5))
                            }
                        }
                    }
                }
                .liquidGlassCard(cornerRadius: 16, shadow: false)
                .padding(14)
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe), let s = TextDecoding.decode(d.prefix(8 << 20))?.0 else { return }
        let sep: Character = url.pathExtension.lowercased() == "tsv" ? "\t" : (s.prefix(2000).filter { $0 == ";" }.count > s.prefix(2000).filter { $0 == "," }.count ? ";" : ",")
        var out: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var it = s.makeIterator()
        while let c = it.next() {
            if quoted {
                if c == "\"" {
                    if let n = it.next() {
                        if n == "\"" { field.append("\"") } else {
                            quoted = false
                            if n == sep { row.append(field); field = "" }
                            else if n == "\n" || n == "\r\n" { row.append(field); field = ""; out.append(row); row = [] }
                            else { field.append(n) }
                        }
                    } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty {
                quoted = true
            } else if c == sep {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(field); field = ""; out.append(row); row = []
                if out.count >= 2000 { break }
            } else { field.append(c) }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); out.append(row) }
        rows = out
    }
}

// MARK: Scanner documenti

/// Scansiona documenti con la fotocamera e li salva come PDF.
struct DocumentScanner: UIViewControllerRepresentable {
    let folder: URL
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var library

    func makeUIViewController(context: Context) -> UIViewController {
        guard VNDocumentCameraViewController.isSupported else {
            let vc = UIHostingController(rootView: GlassScreen {
                GlassEmptyState(symbol: "camera.fill", title: "Scanner non disponibile", message: "Questo dispositivo non supporta la scansione.")
            })
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { dismiss() }
            return vc
        }
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: UIViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: DocumentScanner
        init(parent: DocumentScanner) { self.parent = parent }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            let images = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
            let name = "Scansione \(Date().formatted(.dateTime.year().month().day().hour().minute()))".replacingOccurrences(of: "/", with: "-")
            let dst = FileOps.uniqueURL(parent.folder.appendingPathComponent(name + ".pdf"))
            PDFMaker.write(images: images, to: dst)
            Task { @MainActor in
                parent.library.refresh()
                parent.library.showToast("Salvato \(dst.lastPathComponent)")
            }
            parent.dismiss()
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { parent.dismiss() }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { parent.dismiss() }
    }
}

enum PDFMaker {
    /// Crea un PDF con una pagina per immagine (formato A4, immagine centrata).
    static func write(images: [UIImage], to url: URL) {
        let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
        let renderer = UIGraphicsPDFRenderer(bounds: a4)
        try? renderer.writePDF(to: url) { ctx in
            for img in images {
                ctx.beginPage()
                let s = min(a4.width / img.size.width, a4.height / img.size.height)
                let w = img.size.width * s, h = img.size.height * s
                img.draw(in: CGRect(x: (a4.width - w) / 2, y: (a4.height - h) / 2, width: w, height: h))
            }
        }
    }
}
