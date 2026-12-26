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
        case auto, text, hex
        var id: String { rawValue }
        var label: String { self == .auto ? "Anteprima" : (self == .text ? "Testo" : "Esadecimale") }
    }

    private var kind: FileKind { FileKind.of(url) }
    private var inLibrary: Bool { FileOps.isInside(url, Workspace.documents) }

    var body: some View {
        content
            .navigationTitle(url.lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Vista", selection: $mode) {
                            ForEach(Mode.allCases) { Text($0.label).tag($0) }
                        }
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
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .fileSheets($sheet)
            .navigationDestination(isPresented: $asArchive) { ArchiveView(url: url) }
            .onAppear { if inLibrary { library.noteOpened(url) } }
    }

    @ViewBuilder private var content: some View {
        switch effectiveMode {
        case .hex: HexViewer(url: url)
        case .text: TextFileEditor(url: url, editable: inLibrary)
        case .auto:
            if forceQuickLook { QuickLookView(urls: [url]).ignoresSafeArea(edges: .bottom) }
            else {
                switch kind {
                case .text, .code, .json, .plist: TextFileEditor(url: url, editable: inLibrary, pretty: kind == .json || kind == .plist)
                case .markdown: MarkdownViewer(url: url, editable: inLibrary)
                case .csv: CSVViewer(url: url)
                case .pdf: PDFViewer(url: url).ignoresSafeArea(edges: .bottom)
                default:
                    if kind == .other && !QLPreviewController.canPreview(url as QLPreviewItem) { HexViewer(url: url) }
                    else { QuickLookView(urls: siblings).ignoresSafeArea(edges: .bottom) }
                }
            }
        }
    }

    private var effectiveMode: Mode { mode }

    /// Per immagini e video: scorre tra i file dello stesso tipo nella cartella.
    private var siblings: [URL] {
        guard [.image, .video].contains(kind) else { return [url] }
        let dir = url.deletingLastPathComponent()
        let all = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { [.image, .video].contains(FileKind.of($0)) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let target = FileOps.canonicalPath(url)
        guard let i = all.firstIndex(where: { FileOps.canonicalPath($0) == target }) else { return [url] }
        return Array(all[i...] + all[..<i])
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

struct TextFileEditor: View {
    let url: URL
    var editable = true
    var pretty = false
    @State private var text = ""
    @State private var original = ""
    @State private var encoding: String.Encoding = .utf8
    @State private var binary = false
    @State private var truncated = false
    @State private var fontSize: CGFloat = 15
    @State private var monospaced = true
    @State private var find = ""
    @State private var editing = false
    @Environment(LibraryStore.self) private var library

    var body: some View {
        ZStack {
            AppGlassBackground()
            if binary {
                GlassScreen {
                    GlassEmptyState(symbol: "questionmark.square.dashed", title: "File binario",
                                    message: "Il contenuto non è testo. Usa la vista Esadecimale dal menu.")
                }
            } else {
                VStack(spacing: 10) {
                    if truncated {
                        GlassStatusPill(title: "Mostrati i primi 5 MB (sola lettura)", symbol: "scissors")
                    }
                    if !find.isEmpty {
                        GlassStatusPill(title: "\(occurrences) risultati per «\(find)»", symbol: "magnifyingglass")
                    }
                    TextEditor(text: $text)
                        .font(monospaced ? .system(size: fontSize, design: .monospaced) : .system(size: fontSize))
                        .scrollContentBackground(.hidden)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .disabled(!editable || truncated || !editing)
                        .padding(10)
                        .liquidGlassCard(cornerRadius: 22, shadow: false)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .searchable(text: $find, prompt: "Trova nel testo")
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button { fontSize = max(9, fontSize - 1) } label: { Image(systemName: "textformat.size.smaller") }
                Button { fontSize = min(32, fontSize + 1) } label: { Image(systemName: "textformat.size.larger") }
                Button { monospaced.toggle() } label: { Image(systemName: monospaced ? "textformat" : "chevron.left.forwardslash.chevron.right") }
                Spacer()
                Text(stats).font(.caption2).foregroundStyle(.secondary)
                Spacer()
                if editable && !truncated && !binary {
                    if editing {
                        Button("Salva", action: save).disabled(text == original)
                    } else {
                        Button("Modifica") { editing = true }
                    }
                }
            }
        }
        .task(id: url) { load() }
    }

    private var occurrences: Int { find.isEmpty ? 0 : text.lowercased().components(separatedBy: find.lowercased()).count - 1 }
    private var stats: String {
        let lines = text.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        return "\(lines) righe · \(text.count) caratteri"
    }

    private func load() {
        guard let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        let limit = 5 << 20
        let data = (try? h.read(upToCount: limit + 1)) ?? Data()
        truncated = data.count > limit
        let slice = data.prefix(limit)
        if pretty, !truncated, let p = TextDecoding.pretty(slice, url: url) {
            text = p; original = p; encoding = .utf8
            return
        }
        guard let (s, enc) = TextDecoding.decode(slice) else { binary = true; return }
        text = s; original = s; encoding = enc
    }

    private func save() {
        do {
            guard let d = text.data(using: encoding) ?? text.data(using: .utf8) else { return }
            try d.write(to: url, options: .atomic)
            original = text
            editing = false
            library.showToast("Salvato")
        } catch {
            library.errorMessage = error.localizedDescription
        }
    }
}

struct MarkdownViewer: View {
    let url: URL
    let editable: Bool
    @State private var rendered: AttributedString?
    @State private var showSource = false

    var body: some View {
        Group {
            if showSource {
                TextFileEditor(url: url, editable: editable)
            } else {
                GlassScreen {
                    if let rendered {
                        Text(rendered).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).glassSection()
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
        rendered = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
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

/// Vista esadecimale a pagine da 4 KB.
struct HexViewer: View {
    let url: URL
    @State private var page = 0
    @State private var lines: [String] = []
    @State private var size: UInt64 = 0
    private let pageSize = 4096

    var body: some View {
        ZStack {
            AppGlassBackground()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                        Text(l).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                    }
                }
                .padding(14)
                .liquidGlassCard(cornerRadius: 18, shadow: false)
                .padding(12)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button { page = max(0, page - 1) } label: { Image(systemName: "chevron.left") }.disabled(page == 0)
                Spacer()
                Text("Pagina \(page + 1) di \(max(1, Int((size + UInt64(pageSize) - 1) / UInt64(pageSize))))")
                    .font(.caption).monospacedDigit()
                Spacer()
                Button { page += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(UInt64((page + 1) * pageSize) >= size)
            }
        }
        .task(id: page) { load() }
    }

    private func load() {
        guard let f = try? RandomAccessFile(url: url) else { return }
        size = f.size
        let start = UInt64(page * pageSize)
        guard start < size, let d = try? f.read(at: start, count: Int(min(UInt64(pageSize), size - start))) else { lines = []; return }
        let bytes = [UInt8](d)
        lines = stride(from: 0, to: bytes.count, by: 16).map { i in
            let chunk = bytes[i..<min(i + 16, bytes.count)]
            let hex = chunk.map { String(format: "%02X", $0) }.joined(separator: " ")
            let ascii = String(chunk.map { (32...126).contains($0) ? Character(UnicodeScalar($0)) : "." })
            return String(format: "%08llX  ", start + UInt64(i)) + hex.padding(toLength: 48, withPad: " ", startingAt: 0) + " " + ascii
        }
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
