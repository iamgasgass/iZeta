import SwiftUI
import UIKit

/// Stato dell'editor di testo: il contenuto vive nella UITextView, qui restano i dati mostrati attorno.
@MainActor
@Observable
final class EditorModel {
    var lines = 1
    var cursor = (line: 1, column: 1)
    var characters = 0
    var isDirty = false
    var canUndo = false
    var canRedo = false
    @ObservationIgnored weak var view: CodeTextView?

    var text: String { view?.text ?? "" }

    func find(replacing: Bool) { view?.findInteraction?.presentFindNavigator(showingReplace: replacing) }
    func undo() { view?.undoManager?.undo() }
    func redo() { view?.undoManager?.redo() }

    func go(toLine n: Int) {
        guard let view else { return }
        let range = NSRange(location: view.start(ofLine: n), length: 0)
        view.selectedRange = range
        view.scrollRangeToVisible(range)
    }

    /// Sostituisce tutto il testo in modo annullabile.
    func replaceAll(with s: String) {
        guard let view, let all = view.textRange(from: view.beginningOfDocument, to: view.endOfDocument) else { return }
        view.replace(all, withText: s)
    }
}

/// UITextView con numeri di riga e colorazione della sintassi.
final class CodeTextView: UITextView {
    var showsLineNumbers = true { didSet { updateGutter() } }
    private(set) var lineStarts: [Int] = [0]
    private let gutter = GutterView()

    init() {
        // TextKit 1: serve la posizione esatta di ogni riga per la numerazione
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: container)
        gutter.owner = self
        gutter.backgroundColor = .clear
        gutter.isUserInteractionEnabled = false
        addSubview(gutter)
        backgroundColor = .clear
        autocorrectionType = .no
        autocapitalizationType = .none
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        spellCheckingType = .no
        isFindInteractionEnabled = true
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
    }

    required init?(coder: NSCoder) { fatalError("non usato") }

    func indexLines() {
        let ns = textStorage.mutableString
        var starts = [0]
        var pos = 0
        let n = ns.length
        var buffer = [unichar](repeating: 0, count: 65_536)
        while pos < n {
            let count = min(buffer.count, n - pos)
            ns.getCharacters(&buffer, range: NSRange(location: pos, length: count))
            for i in 0..<count where buffer[i] == 0x0A || (buffer[i] == 0x0D && !(i + 1 < count ? buffer[i + 1] == 0x0A : pos + count < n && ns.character(at: pos + count) == 0x0A)) {
                starts.append(pos + i + 1)
            }
            pos += count
        }
        lineStarts = starts
        updateGutter()
    }

    /// Riga (da 0) che contiene la posizione.
    func line(at location: Int) -> Int {
        var lo = 0, hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= location { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    func start(ofLine n: Int) -> Int { lineStarts[min(max(n - 1, 0), lineStarts.count - 1)] }

    fileprivate var numberFont: UIFont { .monospacedDigitSystemFont(ofSize: max(8, (font?.pointSize ?? 14) * 0.75), weight: .regular) }

    fileprivate var gutterWidth: CGFloat {
        guard showsLineNumbers else { return 0 }
        let digits = max(2, String(lineStarts.count).count)
        return ceil(("8" as NSString).size(withAttributes: [.font: numberFont]).width * CGFloat(digits)) + 12
    }

    func updateGutter() {
        let inset = UIEdgeInsets(top: 10, left: gutterWidth + 4, bottom: 10, right: 6)
        if textContainerInset != inset { textContainerInset = inset }
        gutter.isHidden = !showsLineNumbers
        setNeedsLayout()
        gutter.setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gutter.frame = CGRect(x: 0, y: contentOffset.y, width: gutterWidth, height: bounds.height)
        gutter.setNeedsDisplay()
    }
}

/// Colonna dei numeri di riga: disegna solo le righe visibili.
private final class GutterView: UIView {
    weak var owner: CodeTextView?

    override func draw(_ rect: CGRect) {
        guard let v = owner, v.showsLineNumbers else { return }
        let lm = v.layoutManager
        let length = v.textStorage.length
        let visible = CGRect(x: 0, y: v.contentOffset.y - v.textContainerInset.top, width: v.bounds.width, height: v.bounds.height)
        let attrs: [NSAttributedString.Key: Any] = [.font: v.numberFont, .foregroundColor: UIColor.tertiaryLabel]
        func draw(_ n: Int, _ r: CGRect) {
            let s = String(n) as NSString
            let size = s.size(withAttributes: attrs)
            let y = r.minY + v.textContainerInset.top - v.contentOffset.y + (r.height - size.height) / 2
            s.draw(at: CGPoint(x: bounds.width - size.width - 6, y: y), withAttributes: attrs)
        }
        if length > 0 {
            let glyphs = lm.glyphRange(forBoundingRect: visible, in: v.textContainer)
            let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            var line = v.line(at: chars.location)
            while line < v.lineStarts.count, v.lineStarts[line] < length, v.lineStarts[line] <= NSMaxRange(chars) {
                let g = lm.glyphIndexForCharacter(at: v.lineStarts[line])
                draw(line + 1, lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil))
                line += 1
            }
        }
        // l'ultima riga vuota non ha caratteri: ha un suo rettangolo
        if length == 0 || v.lineStarts.last == length {
            var r = lm.extraLineFragmentRect
            if r.isEmpty { r = CGRect(x: 0, y: 0, width: 10, height: v.font?.lineHeight ?? 17) }
            draw(v.lineStarts.count, r)
        }
    }
}

struct CodeEditor: UIViewRepresentable {
    let model: EditorModel
    let initialText: String
    /// Cambia quando il testo va ricaricato dal file.
    let version: Int
    let language: SyntaxHighlighter.Language
    var editable: Bool
    var fontSize: CGFloat
    var monospaced: Bool
    var lineNumbers: Bool
    var highlighting: Bool

    func makeUIView(context: Context) -> CodeTextView {
        let v = CodeTextView()
        v.delegate = context.coordinator
        v.inputAccessoryView = KeyBar(target: v)
        model.view = v
        return v
    }

    func updateUIView(_ v: CodeTextView, context: Context) {
        let c = context.coordinator
        c.parent = self
        let font: UIFont = monospaced ? .monospacedSystemFont(ofSize: fontSize, weight: .regular) : .systemFont(ofSize: fontSize)
        let restyle = v.font != font
        if c.version != version {
            c.version = version
            v.text = initialText
            v.undoManager?.removeAllActions()
            v.indexLines()
        }
        if restyle || v.font != font { v.font = font; v.textColor = .label; v.updateGutter() }
        if v.isEditable != editable { v.isEditable = editable }
        if v.showsLineNumbers != lineNumbers { v.showsLineNumbers = lineNumbers }
        c.highlightIfNeeded(v, key: "\(version)-\(fontSize)-\(monospaced)-\(highlighting)-\(language)")
        DispatchQueue.main.async { c.report(v) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CodeEditor
        var version = -1
        private var key = ""
        private var pending: Task<Void, Never>?
        private var highlighter: SyntaxHighlighter?
        private var language: SyntaxHighlighter.Language?
        /// Oltre questa lunghezza la colorazione rallenterebbe la scrittura.
        private static let limit = 300_000

        init(_ parent: CodeEditor) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            guard let v = textView as? CodeTextView else { return }
            v.indexLines()
            if !parent.model.isDirty { parent.model.isDirty = true }
            report(v)
            schedule(v, delay: 250)
        }

        func textViewDidChangeSelection(_ textView: UITextView) { if let v = textView as? CodeTextView { report(v) } }

        func report(_ v: CodeTextView) {
            let m = parent.model
            let loc = min(v.selectedRange.location, v.textStorage.length)
            let line = v.line(at: loc)
            let new = (line: line + 1, column: loc - v.lineStarts[line] + 1)
            if m.cursor != new { m.cursor = new }
            if m.lines != v.lineStarts.count { m.lines = v.lineStarts.count }
            if m.characters != v.textStorage.length { m.characters = v.textStorage.length }
            let u = v.undoManager?.canUndo ?? false, r = v.undoManager?.canRedo ?? false
            if m.canUndo != u { m.canUndo = u }
            if m.canRedo != r { m.canRedo = r }
        }

        func highlightIfNeeded(_ v: CodeTextView, key new: String) {
            guard key != new else { return }
            key = new
            schedule(v, delay: 0)
        }

        private func schedule(_ v: CodeTextView, delay: Int) {
            pending?.cancel()
            guard parent.highlighting, parent.language != .plain, v.textStorage.length <= Self.limit else {
                if delay == 0 { v.textStorage.addAttribute(.foregroundColor, value: UIColor.label, range: NSRange(location: 0, length: v.textStorage.length)) }
                return
            }
            if language != parent.language {
                language = parent.language
                highlighter = SyntaxHighlighter(language: parent.language)
            }
            guard let highlighter else { return }
            pending = Task { [weak v] in
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                guard !Task.isCancelled, let v, let text = v.text else { return }
                let tokens = await Task.detached(priority: .userInitiated) { highlighter.tokens(in: text) }.value
                // mentre si calcolava il testo può essere cambiato: ci penserà il giro successivo;
                // durante la composizione (cinese, giapponese…) gli attributi non vanno toccati
                guard !Task.isCancelled, v.markedTextRange == nil, v.textStorage.length == (text as NSString).length else { return }
                let s = v.textStorage
                s.beginEditing()
                s.addAttribute(.foregroundColor, value: UIColor.label, range: NSRange(location: 0, length: s.length))
                for (r, t) in tokens where NSMaxRange(r) <= s.length { s.addAttribute(.foregroundColor, value: t.color, range: r) }
                s.endEditing()
                v.typingAttributes[.foregroundColor] = UIColor.label
            }
        }
    }
}

extension SyntaxHighlighter.Token {
    var color: UIColor {
        func pair(_ light: UInt32, _ dark: UInt32) -> UIColor {
            UIColor { t in
                let v = t.userInterfaceStyle == .dark ? dark : light
                return UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
            }
        }
        switch self {
        case .comment: return pair(0x6B7785, 0x8A96A3)
        case .string: return pair(0xB3261E, 0xFF8A80)
        case .keyword: return pair(0x8E24AA, 0xE39BF5)
        case .number: return pair(0x1C5BD8, 0x9DBBFF)
        case .type: return pair(0x00707A, 0x6FD9DE)
        case .tag: return pair(0x1C5BD8, 0x82B1FF)
        case .attribute: return pair(0xA04A00, 0xFFB86B)
        case .function: return pair(0x33691E, 0xA5D67B)
        }
    }
}

/// Tasti utili per il codice, sopra la tastiera.
private final class KeyBar: UIInputView {
    private weak var target: UITextView?

    init(target: UITextView) {
        self.target = target
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 44), inputViewStyle: .keyboard)
        autoresizingMask = .flexibleWidth
        let stack = UIStackView()
        stack.spacing = 2
        for (title, insert) in [("⇥", "\t")] + "{}()[]<>/\\|=\"'`;:$#&*_-+".map({ (String($0), String($0)) }) {
            let b = UIButton(type: .system, primaryAction: UIAction(title: title) { [weak target] _ in target?.insertText(insert) })
            b.titleLabel?.font = .monospacedSystemFont(ofSize: 18, weight: .medium)
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
            stack.addArrangedSubview(b)
        }
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        let hide = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "keyboard.chevron.compact.down")) { [weak target] _ in target?.resignFirstResponder() })
        hide.accessibilityLabel = "Nascondi la tastiera"
        for v in [scroll, stack, hide] { v.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(scroll)
        addSubview(hide)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            hide.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -6), hide.centerYAnchor.constraint(equalTo: centerYAnchor),
            hide.widthAnchor.constraint(equalToConstant: 44),
            scroll.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 6), scroll.trailingAnchor.constraint(equalTo: hide.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor), stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor), stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("non usato") }
}

/// Codifiche proposte per aprire e salvare un file di testo.
enum TextEncodings {
    static let all: [(String, String.Encoding)] = {
        func cf(_ e: CFStringEncodings) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue)))
        }
        return [("Unicode (UTF-8)", .utf8), ("Unicode (UTF-16)", .utf16), ("Unicode (UTF-16 LE)", .utf16LittleEndian), ("Unicode (UTF-16 BE)", .utf16BigEndian),
                ("Europa occidentale (Windows-1252)", .windowsCP1252), ("Europa occidentale (Latin-1)", .isoLatin1), ("Europa occidentale (Mac)", .macOSRoman),
                ("Europa orientale (Windows-1250)", .windowsCP1250), ("Cirillico (Windows-1251)", .windowsCP1251), ("Cirillico (KOI8-R)", cf(.KOI8_R)),
                ("Greco (Windows-1253)", .windowsCP1253), ("Turco (Windows-1254)", .windowsCP1254), ("Ebraico (Windows-1255)", cf(.windowsHebrew)),
                ("Arabo (Windows-1256)", cf(.windowsArabic)), ("Cinese semplificato (GB18030)", cf(.GB_18030_2000)), ("Cinese tradizionale (Big5)", cf(.big5)),
                ("Giapponese (Shift-JIS)", .shiftJIS), ("Giapponese (EUC)", .japaneseEUC), ("Coreano (EUC-KR)", cf(.EUC_KR))]
    }()

    static func label(_ e: String.Encoding) -> String { all.first { $0.1 == e }?.0 ?? "Altra" }
}

/// Editor di testo e codice.
struct TextFileEditor: View {
    let url: URL
    var editable = true
    /// Mostra leggibili i plist binari; al salvataggio tornano nel formato originale.
    var pretty = false
    @State private var model = EditorModel()
    @State private var text = ""
    @State private var version = 0
    @State private var encoding: String.Encoding = .utf8
    @State private var hasBOM = false
    @State private var binaryPlist = false
    @State private var binary = false
    @State private var truncated = false
    @State private var editing = false
    @State private var askLine = false
    @State private var lineText = ""
    @State private var confirmReload: String.Encoding?
    @State private var modifiedOnDisk: Date?
    @State private var confirmOverwrite = false
    @AppStorage("editorFontSize") private var fontSize = 14.0
    @AppStorage("editorMonospaced") private var monospaced = true
    @AppStorage("editorLineNumbers") private var lineNumbers = true
    @AppStorage("editorHighlighting") private var highlighting = true
    @Environment(LibraryStore.self) private var library

    private var canEdit: Bool { editable && !truncated && !binary }
    private var language: SyntaxHighlighter.Language { SyntaxHighlighter.language(for: url) }

    var body: some View {
        ZStack {
            AppGlassBackground()
            if binary {
                GlassScreen {
                    GlassEmptyState(symbol: "questionmark.square.dashed", title: "File binario",
                                    message: "Il contenuto non è testo. Usa la vista Esadecimale dal menu.")
                }
            } else {
                VStack(spacing: 8) {
                    if truncated { GlassStatusPill(title: "Mostrati i primi 5 MB (sola lettura)", symbol: "scissors") }
                    CodeEditor(model: model, initialText: text, version: version, language: language, editable: canEdit && editing,
                               fontSize: fontSize, monospaced: monospaced, lineNumbers: lineNumbers, highlighting: highlighting)
                        .liquidGlassCard(cornerRadius: 22, shadow: false)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                optionsMenu
                Button { model.find(replacing: canEdit && editing) } label: { Image(systemName: "magnifyingglass") }
                    .accessibilityLabel("Trova e sostituisci")
                Spacer()
                Button { lineText = ""; askLine = true } label: {
                    Text("Riga \(model.cursor.line):\(model.cursor.column) di \(model.lines)").font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                if canEdit && editing {
                    Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!model.canUndo)
                    Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }.disabled(!model.canRedo)
                    Button("Salva") { save() }.disabled(!model.isDirty)
                } else if canEdit {
                    Button("Modifica") { editing = true }
                }
            }
        }
        .alert("Vai alla riga", isPresented: $askLine) {
            TextField("1 – \(model.lines)", text: $lineText).keyboardType(.numberPad)
            Button("Vai") { if let n = Int(lineText) { model.go(toLine: n) } }
            Button("Annulla", role: .cancel) {}
        }
        .confirmationDialog("Riaprire il file perdendo le modifiche?", isPresented: Binding(get: { confirmReload != nil }, set: { if !$0 { confirmReload = nil } }),
                            titleVisibility: .visible) {
            Button("Riapri senza salvare", role: .destructive) { if let e = confirmReload { load(as: e) } }
        }
        .confirmationDialog("Il file è cambiato dopo l'apertura. Sostituirlo con questo testo?", isPresented: $confirmOverwrite, titleVisibility: .visible) {
            Button("Sostituisci", role: .destructive) { save(force: true) }
        }
        .navigationBarBackButtonHidden(model.isDirty)
        .toolbar {
            if model.isDirty { ToolbarItem(placement: .topBarLeading) { UnsavedBackButton(save: { save() }) } }
        }
        .preference(key: UnsavedChanges.self, value: model.isDirty)
        .task(id: url) { load(as: nil) }
    }

    private var optionsMenu: some View {
        Menu {
            Section {
                Button { fontSize = min(32, fontSize + 1) } label: { Label("Testo più grande", systemImage: "textformat.size.larger") }
                Button { fontSize = max(8, fontSize - 1) } label: { Label("Testo più piccolo", systemImage: "textformat.size.smaller") }
                Toggle("Numeri di riga", isOn: $lineNumbers)
                Toggle("Colora la sintassi", isOn: $highlighting)
                Toggle("Carattere a larghezza fissa", isOn: $monospaced)
            }
            if canEdit && editing && language == .json {
                Button {
                    if let p = JSONFormatter.pretty(model.text) { model.replaceAll(with: p) } else { library.showToast("Il JSON contiene errori") }
                } label: { Label("Formatta JSON", systemImage: "curlybraces") }
            }
            if !binaryPlist {
                Menu("Riapri come…") {
                    ForEach(TextEncodings.all, id: \.0) { e in
                        Button(e.0) { if model.isDirty { confirmReload = e.1 } else { load(as: e.1) } }
                    }
                }
                if canEdit {
                    Menu("Salva come codifica…") {
                        ForEach(TextEncodings.all, id: \.0) { e in Button(e.0) { save(as: e.1) } }
                    }
                }
                Text("Codifica: \(TextEncodings.label(encoding))")
            }
            Text("\(model.characters) caratteri")
        } label: { Image(systemName: "textformat") }
    }

    private var diskDate: Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }

    private func load(as forced: String.Encoding?) {
        guard let h = try? FileHandle(forReadingFrom: url) else { library.errorMessage = "Impossibile aprire il file."; return }
        defer { try? h.close() }
        let limit = 5 << 20
        let data = (try? h.read(upToCount: limit + 1)) ?? Data()
        truncated = data.count > limit
        let slice = data.prefix(limit)
        modifiedOnDisk = diskDate
        binary = false
        binaryPlist = false
        hasBOM = slice.starts(with: [0xEF, 0xBB, 0xBF])
        if let forced {
            guard let s = String(data: hasBOM && forced == .utf8 ? slice.dropFirst(3) : slice, encoding: forced) else {
                library.errorMessage = "Il file non è leggibile come «\(TextEncodings.label(forced))»."
                return
            }
            show(s, forced)
            return
        }
        // solo i plist che non sono già testo hanno bisogno di una conversione
        let isText = slice.starts(with: Data("<".utf8)) || hasBOM
        if pretty, !truncated, !isText, let p = TextDecoding.pretty(slice, url: url), url.pathExtension.lowercased() != "json", url.pathExtension.lowercased() != "geojson" {
            binaryPlist = true
            show(p, .utf8)
            return
        }
        guard let (s, enc) = TextDecoding.decode(slice) else { binary = true; return }
        show(s, enc)
    }

    private func show(_ s: String, _ e: String.Encoding) {
        text = s
        encoding = e
        version += 1
        model.isDirty = false
    }

    private func save(as other: String.Encoding? = nil, force: Bool = false) {
        if !force, let a = modifiedOnDisk, let b = diskDate, b.timeIntervalSince(a) > 0.01 { confirmOverwrite = true; return }
        let target = other ?? encoding
        do {
            var d: Data
            if binaryPlist {
                guard !url.pathExtension.lowercased().contains("mobileprovision") else { throw ArchiveError.io("I profili firmati non si possono modificare.") }
                let obj = try PropertyListSerialization.propertyList(from: Data(model.text.utf8), format: nil)
                d = try PropertyListSerialization.data(fromPropertyList: obj, format: .binary, options: 0)
            } else {
                guard let encoded = model.text.data(using: target) else {
                    throw ArchiveError.io("Il testo contiene caratteri che la codifica «\(TextEncodings.label(target))» non prevede. Scegli «Salva come codifica… › Unicode (UTF-8)».")
                }
                d = encoded
                if hasBOM && target == .utf8 { d = Data([0xEF, 0xBB, 0xBF]) + d }
            }
            try AtomicWrite.write(d, to: url)
            encoding = target
            modifiedOnDisk = diskDate
            model.isDirty = false
            library.refresh()
            library.showToast("Salvato")
        } catch {
            library.errorMessage = error.localizedDescription
        }
    }
}

/// Scrittura sicura che conserva i permessi del file sostituito.
enum AtomicWrite {
    static func write(_ d: Data, to url: URL) throws {
        let mode = FileMode.of(url)
        try d.write(to: url, options: .atomic)
        if let mode { try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: mode.mode)], ofItemAtPath: url.path) }
    }
}

/// Segnala al contenitore che ci sono modifiche: finché non sono salvate la vista non si può cambiare.
struct UnsavedChanges: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// "Indietro" quando ci sono modifiche da salvare.
struct UnsavedBackButton: View {
    let save: () -> Void
    @State private var asking = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button { asking = true } label: { Image(systemName: "chevron.left") }
            .accessibilityLabel("Indietro")
            .confirmationDialog("Ci sono modifiche non salvate.", isPresented: $asking, titleVisibility: .visible) {
                Button("Salva") { save() }
                Button("Esci senza salvare", role: .destructive) { dismiss() }
                Button("Continua a modificare", role: .cancel) {}
            }
    }
}
