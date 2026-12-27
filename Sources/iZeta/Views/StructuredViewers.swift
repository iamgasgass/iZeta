import SwiftUI

// MARK: Property list e JSON

@MainActor
@Observable
final class PlistModel {
    var document: PlistDocument
    var isDirty = false
    init(_ d: PlistDocument) { document = d }

    func change(_ path: [Int], _ body: (inout PlistValue) -> Void) {
        document.root.update(at: path, body)
        isDirty = true
    }
}

/// Editor ad albero per property list (XML e binarie) e JSON.
struct PlistEditorView: View {
    let url: URL
    var editable = true
    @State private var model: PlistModel?
    @State private var failure: String?
    @State private var asText = false
    @State private var textDirty = false
    @Environment(LibraryStore.self) private var library

    var body: some View {
        Group {
            if asText {
                TextFileEditor(url: url, editable: editable, pretty: true)
            } else if let model {
                PlistLevelView(model: model, path: [], title: url.lastPathComponent, editable: editable && !model.document.readOnly, save: save)
                    .navigationBarBackButtonHidden(model.isDirty)
                    .toolbar { if model.isDirty { ToolbarItem(placement: .topBarLeading) { UnsavedBackButton(save: save) } } }
            } else if let failure {
                GlassScreen {
                    GlassErrorText(message: failure)
                    Button("Apri come testo") { asText = true }.buttonStyle(LiquidGlassButtonStyle())
                }
            } else { ProgressView() }
        }
        .toolbar {
            if model?.isDirty != true, !textDirty, failure == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        asText.toggle()
                        if !asText { load() }
                    } label: { Image(systemName: asText ? "list.bullet.indent" : "doc.plaintext") }
                    .accessibilityLabel(asText ? "Mostra come albero" : "Mostra come testo")
                }
            }
        }
        .onPreferenceChange(UnsavedChanges.self) { textDirty = $0 }
        .preference(key: UnsavedChanges.self, value: model?.isDirty == true || textDirty)
        .task(id: url) { load() }
    }

    private func load() {
        do {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size < 64 << 20 else { throw ArchiveError.io("File troppo grande per l'editor ad albero.") }
            model = PlistModel(try PlistDocument(data: try Data(contentsOf: url)))
            failure = nil
        } catch { failure = error.localizedDescription }
    }

    private func save() {
        guard let model else { return }
        do {
            try AtomicWrite.write(try model.document.data(), to: url)
            model.isDirty = false
            library.refresh()
            library.showToast("Salvato")
        } catch { library.errorMessage = error.localizedDescription }
    }
}

/// Un livello dell'albero: dizionario o elenco.
private struct PlistLevelView: View {
    let model: PlistModel
    let path: [Int]
    let title: String
    let editable: Bool
    let save: () -> Void
    @State private var query = ""
    @State private var editing: Target?

    private struct Target: Identifiable { let index: Int; var id: Int { index } }
    private struct Row: Identifiable { let id: Int; let key: String; let value: PlistValue }

    private var value: PlistValue { model.document.root.value(at: path) ?? .null }

    private var rows: [Row] {
        let all: [Row]
        switch value {
        case .dictionary(let d): all = d.enumerated().map { Row(id: $0.offset, key: $0.element.key, value: $0.element.value) }
        case .array(let a): all = a.enumerated().map { Row(id: $0.offset, key: "Elemento \($0.offset)", value: $0.element) }
        default: all = []
        }
        guard !query.isEmpty else { return all }
        return all.filter { $0.key.localizedCaseInsensitiveContains(query) || (!$0.value.isContainer && $0.value.text.localizedCaseInsensitiveContains(query)) }
    }

    var body: some View {
        List {
            if path.isEmpty && model.document.readOnly {
                Label("File firmato: sola lettura", systemImage: "lock.fill").font(.footnote).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            if !value.isContainer {
                Text(value.text).textSelection(.enabled).listRowBackground(Color.glassLine.opacity(0.06))
            }
            ForEach(rows) { r in
                Group {
                    if r.value.isContainer {
                        NavigationLink {
                            PlistLevelView(model: model, path: path + [r.id], title: r.key, editable: editable, save: save)
                        } label: { label(r) }
                    } else {
                        Button { editing = Target(index: r.id) } label: { label(r) }.buttonStyle(.plain)
                    }
                }
                .listRowBackground(Color.glassLine.opacity(0.06))
                .contextMenu {
                    Button { UIPasteboard.general.string = r.value.text } label: { Label("Copia valore", systemImage: "doc.on.doc") }
                    Button { UIPasteboard.general.string = r.key } label: { Label("Copia nome", systemImage: "textformat") }
                    if editable {
                        Button { editing = Target(index: r.id) } label: { Label("Modifica nome e tipo", systemImage: "pencil") }
                        Button { model.change(path) { $0.append(r.value, key: r.key) } } label: { Label("Duplica", systemImage: "plus.square.on.square") }
                        Button(role: .destructive) { model.change(path) { $0.remove(at: r.id) } } label: { Label("Elimina", systemImage: "trash") }
                    }
                }
                .swipeActions {
                    if editable { Button(role: .destructive) { model.change(path) { $0.remove(at: r.id) } } label: { Label("Elimina", systemImage: "trash") } }
                }
            }
            .onMove(perform: editable && query.isEmpty ? { from, to in
                guard let f = from.first else { return }
                model.change(path) { $0.moveChild(from: f, to: to > f ? to - 1 : to) }
            } : nil)
        }
        .scrollContentBackground(.hidden)
        .background { AppGlassBackground() }
        .searchable(text: $query, prompt: "Cerca nome o valore")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .viewerBar(shown: editable) {
            Menu {
                ForEach(PlistValue.Kind.allCases.filter { $0 != .null || model.document.format == .json }) { k in
                    Button { add(k) } label: { Label(k.label, systemImage: k.symbol) }
                }
            } label: { Label("Aggiungi", systemImage: "plus").fixedSize() }
            .disabled(!value.isContainer)
            Spacer()
            if path.isEmpty && model.document.format != .json {
                Menu(model.document.format.label) {
                    ForEach([PlistDocument.Format.xml, .binary]) { f in Button(f.label) { model.document.format = f; model.isDirty = true } }
                }
                Spacer()
            }
            Button("Salva", action: save).disabled(!model.isDirty)
        }
        .sheet(item: $editing) { t in PlistValueSheet(model: model, path: path, index: t.index, editable: editable) }
    }

    private func add(_ k: PlistValue.Kind) {
        model.change(path) { $0.append(k.emptyValue) }
        if !(k == .dictionary || k == .array) { editing = Target(index: value.childCount - 1) }
    }

    private func label(_ r: Row) -> some View {
        HStack(spacing: 12) {
            Image(systemName: r.value.kind.symbol).foregroundStyle(Color.izetaAccent).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.key).font(.system(.subheadline, design: .rounded, weight: .semibold)).lineLimit(2)
                Text(r.value.text.isEmpty ? "vuoto" : String(r.value.text.prefix(300))).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

private struct PlistValueSheet: View {
    let model: PlistModel
    let path: [Int]
    let index: Int
    let editable: Bool
    @State private var key = ""
    @State private var kind = PlistValue.Kind.string
    @State private var text = ""
    @State private var flag = false
    @State private var date = Date()
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    private var parent: PlistValue { model.document.root.value(at: path) ?? .null }

    var body: some View {
        NavigationStack {
            GlassScreen {
                VStack(alignment: .leading, spacing: 12) {
                    if case .dictionary = parent {
                        GlassFieldLabel("Nome")
                        GlassTextFieldSurface { TextField("Nome", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled() }
                    }
                    Picker("Tipo", selection: $kind) {
                        ForEach(PlistValue.Kind.allCases.filter { model.document.format != .json ? $0 != .null : ($0 != .date && $0 != .data) }) { Text($0.label).tag($0) }
                    }
                    .tint(Color.izetaAccent)
                    switch kind {
                    case .bool: Toggle("Valore", isOn: $flag)
                    case .date: DatePicker("Valore", selection: $date)
                    case .dictionary, .array, .null: EmptyView()
                    default:
                        GlassFieldLabel(kind == .data ? "Byte in esadecimale" : "Valore")
                        GlassTextFieldSurface {
                            TextField("Valore", text: $text, axis: .vertical).lineLimit(1...14)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .font(kind == .data ? .system(.footnote, design: .monospaced) : .body)
                                .keyboardType(kind == .integer || kind == .real ? .numbersAndPunctuation : .default)
                        }
                    }
                }
                .disabled(!editable)
                .glassSection()
                if let failure { GlassErrorText(message: failure) }
                if editable { Button("Conferma", action: apply).buttonStyle(LiquidGlassButtonStyle(prominent: true)) }
            }
            .navigationTitle(editable ? "Modifica" : "Valore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(editable ? "Annulla" : "Chiudi") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            guard let v = parent.value(at: [index]) else { return }
            if case .dictionary(let d) = parent { key = d[index].key }
            kind = v.kind
            text = v.isContainer ? "" : v.text
            if case .bool(let b) = v { flag = b }
            if case .date(let d) = v { date = d }
        }
    }

    private func apply() {
        guard let old = parent.value(at: [index]) else { return dismiss() }
        let new: PlistValue?
        switch kind {
        case .bool: new = .bool(flag)
        // si confronta la data mostrata: così i decimi di secondo originali non vanno persi
        case .date: new = { if case .date(let d) = old, d == date { return old }; return .date(date) }()
        case .dictionary, .array, .null: new = old.kind == kind ? old : old.converted(to: kind)
        default: new = PlistValue.parse(text, as: kind)
        }
        guard let new else { failure = "Il valore non è valido per il tipo «\(kind.label)»."; return }
        if case .dictionary(let d) = parent, d[index].key != key {
            var renamed = false
            model.change(path) { renamed = $0.renameKey(at: index, to: key) }
            if !renamed { failure = "Il nome «\(key)» è vuoto o esiste già."; return }
        }
        if new != old { model.change(path + [index]) { $0 = new } }
        dismiss()
    }
}

// MARK: SQLite

/// Tabelle di un database SQLite.
struct SQLiteBrowserView: View {
    let url: URL
    var editable = true
    @State private var database: SQLiteDatabase?
    @State private var tables: [(table: SQLiteDatabase.Table, count: Int?)] = []
    @State private var failure: String?
    @State private var dropping: SQLiteDatabase.Table?
    #if DEBUG
    @State private var sampleTable = false
    #endif
    @Environment(LibraryStore.self) private var library

    var body: some View {
        GlassList {
            if let failure { GlassErrorText(message: failure).glassListRow() }
            if let database {
                NavigationLink { SQLConsoleView(database: database) } label: { row("Esegui SQL", "Interroga o modifica il database", "terminal") }
                    .navigationLinkIndicatorVisibility(.hidden)
                    .glassListRow(top: 4, bottom: 4)
                ForEach(tables, id: \.table.id) { t in
                    NavigationLink { SQLTableView(database: database, table: t.table) } label: {
                        row(t.table.name, t.table.isView ? "Vista" : (t.count.map { $0 == 1 ? "1 riga" : "\($0) righe" } ?? "Non leggibile"),
                            t.table.isView ? "eye" : "tablecells")
                    }
                    .navigationLinkIndicatorVisibility(.hidden)
                    .glassListRow(top: 4, bottom: 4)
                    .swipeActions {
                        if !database.readOnly { Button(role: .destructive) { dropping = t.table } label: { Label("Elimina", systemImage: "trash") } }
                    }
                }
                if tables.isEmpty && failure == nil {
                    GlassEmptyState(symbol: "tablecells", title: "Nessuna tabella", message: "Il database è vuoto.").glassListRow()
                }
            }
        }
        .onAppear(perform: load)
        #if DEBUG
        .navigationDestination(isPresented: $sampleTable) { if let database, let t = tables.first?.table { SQLTableView(database: database, table: t) } }
        #endif
        .confirmationDialog("Eliminare «\(dropping?.name ?? "")» con tutte le sue righe? L'operazione non si può annullare.",
                            isPresented: Binding(get: { dropping != nil }, set: { if !$0 { dropping = nil } }), titleVisibility: .visible) {
            Button("Elimina", role: .destructive) {
                if let t = dropping, let database {
                    do { try database.dropTable(t) } catch { library.errorMessage = error.localizedDescription }
                    load()
                }
            }
        }
    }

    private func row(_ title: String, _ detail: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            GlassIconBadge(symbol: symbol, size: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(.body, design: .rounded, weight: .semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            GlassChevron()
        }
        .glassRow()
    }

    private func load() {
        do {
            let db = try database ?? SQLiteDatabase(url: url, readOnly: !editable)
            database = db
            tables = try db.tables().map { ($0, try? db.count($0)) }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-ShowTable") { sampleTable = true }
            #endif
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}

/// Griglia di righe, usata dalle tabelle e dai risultati SQL.
private struct SQLGrid: View {
    let rows: SQLiteDatabase.Rows
    var sort: (column: String, ascending: Bool)?
    var onHeader: ((String) -> Void)?
    var onRow: ((Int) -> Void)?

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                Section {
                    ForEach(rows.rows.indices, id: \.self) { i in
                        HStack(spacing: 0) {
                            ForEach(rows.columns.indices, id: \.self) { c in
                                let v = rows.rows[i].values[c]
                                Text(v == .null ? "NULL" : String(v.text.prefix(200)))
                                    .italic(v == .null)
                                    .foregroundStyle(v == .null ? .tertiary : .primary)
                                    .font(.system(size: 13)).lineLimit(2).frame(width: 150, alignment: .leading).padding(8)
                            }
                        }
                        .background(i % 2 == 0 ? Color.glassLine.opacity(0.06) : .clear)
                        .contentShape(Rectangle())
                        .onTapGesture { onRow?(i) }
                    }
                } header: {
                    HStack(spacing: 0) {
                        ForEach(rows.columns.indices, id: \.self) { c in
                            let name = rows.columns[c]
                            Button { onHeader?(name) } label: {
                                HStack(spacing: 4) {
                                    Text(name).font(.system(size: 13, weight: .bold, design: .rounded)).lineLimit(1)
                                    if let sort, sort.column == name { Image(systemName: sort.ascending ? "chevron.up" : "chevron.down").font(.caption2) }
                                }
                                .frame(width: 150, alignment: .leading).padding(8)
                            }
                            .buttonStyle(.plain)
                            .disabled(onHeader == nil)
                        }
                    }
                    .background(.ultraThinMaterial)
                }
            }
        }
    }
}

private struct SQLTableView: View {
    let database: SQLiteDatabase
    let table: SQLiteDatabase.Table
    @State private var rows = SQLiteDatabase.Rows()
    @State private var columns: [SQLiteDatabase.Column] = []
    @State private var total = 0
    @State private var page = 0
    @State private var filter = ""
    @State private var sort: (column: String, ascending: Bool)?
    @State private var editing: Target?
    @State private var structure = false
    @State private var shared: FileSheet?
    @Environment(LibraryStore.self) private var library
    private let pageSize = 100

    private struct Target: Identifiable { let index: Int?; var id: Int { index ?? -1 } }

    var body: some View {
        ZStack {
            AppGlassBackground()
            if rows.rows.isEmpty {
                GlassEmptyState(symbol: "tablecells", title: filter.isEmpty ? "Nessuna riga" : "Nessun risultato", message: columns.map(\.name).joined(separator: ", ")).padding(18)
            } else {
                SQLGrid(rows: rows, sort: sort, onHeader: { name in
                    sort = sort?.column == name ? (name, !(sort?.ascending ?? true)) : (name, true)
                    page = 0
                    load()
                }, onRow: { editing = Target(index: $0) })
            }
        }
        .navigationTitle(table.name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $filter, prompt: "Filtra le righe")
        .onSubmit(of: .search) { page = 0; load() }
        .onChange(of: filter) { _, f in if f.isEmpty { page = 0; load() } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !database.readOnly && !table.isView { Button { editing = Target(index: nil) } label: { Label("Nuova riga", systemImage: "plus") } }
                    Button { structure = true } label: { Label("Struttura", systemImage: "list.bullet.rectangle") }
                    Button(action: export) { Label("Esporta in CSV", systemImage: "square.and.arrow.up") }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .viewerBar {
            Button { page -= 1; load() } label: { Image(systemName: "chevron.left") }.disabled(page == 0)
            Spacer()
            Text(total == 0 ? "0 righe" : "\(page * pageSize + 1)–\(min(total, (page + 1) * pageSize)) di \(total)").font(.caption).monospacedDigit()
            Spacer()
            Button { page += 1; load() } label: { Image(systemName: "chevron.right") }.disabled((page + 1) * pageSize >= total)
        }
        .sheet(item: $editing) { t in
            SQLRowSheet(database: database, table: table, columns: columns, names: rows.columns, row: t.index.map { rows.rows[$0] }) { load() }
        }
        .sheet(isPresented: $structure) {
            NavigationStack {
                GlassScreen {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(columns, id: \.self) { c in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.name).font(.subheadline.weight(.semibold))
                                Text([c.type.isEmpty ? "senza tipo" : c.type, c.primaryKey > 0 ? "chiave primaria" : nil, c.notNull ? "obbligatorio" : nil,
                                      c.defaultValue.map { "predefinito \($0)" }].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.glassSection()
                    Text(table.sql).font(.system(.caption, design: .monospaced)).textSelection(.enabled).glassInset()
                }
                .navigationTitle("Struttura").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fine") { structure = false } } }
            }
        }
        .fileSheets($shared)
        .onAppear(perform: load)
    }

    private func load() {
        do {
            columns = try database.columns(of: table.name)
            total = try database.count(table, filter: filter)
            if page * pageSize >= total { page = max(0, (total - 1) / pageSize) }
            rows = try database.rows(table, filter: filter, orderBy: sort?.column, ascending: sort?.ascending ?? true, offset: page * pageSize, limit: pageSize)
        } catch { library.errorMessage = error.localizedDescription }
    }

    private func export() {
        let db = database, t = table, f = filter, s = sort
        Task {
            let folder = Workspace.temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let out = folder.appendingPathComponent(t.name.replacingOccurrences(of: "/", with: "-") + ".csv")
            let ok = await library.run("Esportazione", symbol: "square.and.arrow.up") { progress in
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: out.path, contents: nil)
                let h = try FileHandle(forWritingTo: out)
                defer { try? h.close() }
                let total = try db.count(t, filter: f)
                var at = 0
                repeat {
                    try progress.check()
                    let part = try db.rows(t, filter: f, orderBy: s?.column, ascending: s?.ascending ?? true, offset: at, limit: 5000)
                    var text = SQLiteDatabase.csv(part)
                    // l'intestazione va scritta una volta sola
                    if at > 0 { var head = part; head.rows = []; text = String(text.dropFirst(SQLiteDatabase.csv(head).count)) }
                    try h.write(contentsOf: Data(text.utf8))
                    at += 5000
                    progress.update(Double(min(at, total)) / Double(max(total, 1)))
                } while at < total
                return nil
            }
            if ok { shared = .share([out]) }
        }
    }
}

private struct SQLRowSheet: View {
    let database: SQLiteDatabase
    let table: SQLiteDatabase.Table
    let columns: [SQLiteDatabase.Column]
    let names: [String]
    /// Nil per una riga nuova.
    let row: (id: Int64?, values: [SQLiteDatabase.Value])?
    let changed: () -> Void
    @State private var fields: [String] = []
    @State private var nulls: [Bool] = []
    @State private var failure: String?
    @State private var confirm = false
    @Environment(\.dismiss) private var dismiss

    private var editable: Bool { !database.readOnly && !table.isView && (row == nil || row?.id != nil) }

    var body: some View {
        NavigationStack {
            GlassScreen {
                if let failure { GlassErrorText(message: failure) }
                ForEach(fields.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            GlassFieldLabel(columnNames[i])
                            Spacer()
                            if editable { Toggle(row == nil ? "Predefinito" : "NULL", isOn: $nulls[i]).font(.caption).fixedSize() }
                        }
                        if isBlob(i) {
                            Text("\(blobSize(i).byteString) di dati binari").font(.subheadline).foregroundStyle(.secondary)
                        } else if !nulls[i] {
                            TextField("Vuoto", text: $fields[i], axis: .vertical).lineLimit(1...10).disabled(!editable)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                    }
                    .glassInset()
                }
                if editable {
                    Button(row == nil ? "Aggiungi riga" : "Salva", action: save).buttonStyle(LiquidGlassButtonStyle(prominent: true))
                    if row != nil { Button("Elimina riga", role: .destructive) { confirm = true }.buttonStyle(LiquidGlassButtonStyle()) }
                } else if row != nil && !database.readOnly {
                    Text("Le righe di questa tabella si modificano solo con «Esegui SQL».").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(row == nil ? "Nuova riga" : "Riga")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Chiudi") { dismiss() } } }
            .confirmationDialog("Eliminare la riga?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Elimina", role: .destructive) {
                    guard let id = row?.id else { return }
                    perform { try database.delete(table, rows: [id]) }
                }
            }
        }
        .onAppear {
            guard fields.isEmpty else { return }
            fields = row?.values.map(\.text) ?? columns.map { _ in "" }
            nulls = row?.values.map { $0 == .null } ?? columns.map { _ in true }
        }
    }

    private var columnNames: [String] { row == nil ? columns.map(\.name) : names }

    private func isBlob(_ i: Int) -> Bool { if case .blob = row?.values[i] { return true }; return false }
    private func blobSize(_ i: Int) -> Int64 { if case .blob(let d) = row?.values[i] { return Int64(d.count) }; return 0 }

    private func perform(_ body: () throws -> Void) {
        do { try body(); changed(); dismiss() } catch { failure = error.localizedDescription }
    }

    private func save() {
        perform {
            guard let row else {
                try database.insert(table, values: columnNames.indices.filter { !nulls[$0] }.map { (columnNames[$0], .guess(fields[$0])) })
                return
            }
            guard let id = row.id else { return }
            for i in columnNames.indices {
                let old = row.values[i]
                if nulls[i] {
                    if old != .null { try database.update(table, row: id, column: columnNames[i], to: .null) }
                } else if !isBlob(i), old == .null || fields[i] != old.text {
                    // un testo resta testo anche se contiene solo cifre
                    let new: SQLiteDatabase.Value = { if case .text = old { return .text(fields[i]) }; return .guess(fields[i]) }()
                    try database.update(table, row: id, column: columnNames[i], to: new)
                }
            }
        }
    }
}

private struct SQLConsoleView: View {
    let database: SQLiteDatabase
    @State private var sql = "SELECT name, type FROM sqlite_master;"
    @State private var rows: SQLiteDatabase.Rows?
    @State private var failure: String?

    var body: some View {
        ZStack {
            AppGlassBackground()
            VStack(alignment: .leading, spacing: 12) {
                GlassTextFieldSurface {
                    TextField("SELECT …", text: $sql, axis: .vertical).lineLimit(2...8).font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Button("Esegui") {
                    do { rows = try database.query(sql); failure = nil } catch { failure = error.localizedDescription }
                }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
                if let failure { GlassErrorText(message: failure) }
                if let rows {
                    GlassStatusPill(title: "\(rows.rows.count) righe\(rows.truncated ? " (elenco interrotto)" : "") · \(rows.changes) modificate", symbol: "checkmark.circle")
                    SQLGrid(rows: rows)
                } else { Spacer() }
            }
            .padding(14)
        }
        .navigationTitle("SQL")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Esadecimale

/// Vista e modifica esadecimale, a pagine da 4 KB: tocca una riga per cambiarne i byte.
struct HexViewer: View {
    let url: URL
    var editable = false
    @State private var document: HexDocument?
    @State private var page: UInt64 = 0
    @State private var revision = 0
    @State private var editing: Offset?
    @State private var found: Range<UInt64>?
    @State private var asking: Question?
    @State private var input = ""
    @State private var pattern: (bytes: [UInt8], fold: Bool)?
    @State private var strings = false
    @State private var failure: String?
    @State private var searching = false
    @State private var fontSize: CGFloat = 12
    @Environment(LibraryStore.self) private var library
    private let pageSize: UInt64 = 4096
    private let width: UInt64 = 8

    private struct Offset: Identifiable { let at: UInt64; var id: UInt64 { at } }
    private enum Question: String, Identifiable {
        case text = "Trova un testo", hex = "Trova byte esadecimali", offset = "Vai alla posizione"
        var id: String { rawValue }
    }

    var body: some View {
        ZStack {
            AppGlassBackground()
            if let document {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(lineOffsets(document), id: \.self) { at in
                                Button { if editable { editing = Offset(at: at) } } label: { Text(line(document, at)).lineLimit(1) }
                                    .buttonStyle(.plain)
                                    .id(at)
                            }
                        }
                        .id(revision)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liquidGlassCard(cornerRadius: 18, shadow: false)
                        .padding(8)
                    }
                    // 44 caratteri per riga: su schermi stretti il testo si riduce invece di andare a capo
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                        fontSize = min(14, max(7, (w - 40) / (44 * 0.625)))
                    }
                    .onChange(of: found) { _, f in if let f { proxy.scrollTo(f.lowerBound / width * width, anchor: .center) } }
                }
            } else if let failure { GlassErrorText(message: failure).padding(18) }
            if searching { ProgressView("Ricerca…").glassInset().fixedSize() }
        }
        .viewerBar {
            Button { page -= 1; found = nil } label: { Image(systemName: "chevron.left") }.disabled(page == 0)
            Menu {
                Button("Trova un testo…") { input = ""; asking = .text }
                Button("Trova byte esadecimali…") { input = ""; asking = .hex }
                if pattern != nil { Button("Trova successivo") { findNext() } }
                Button("Vai alla posizione…") { input = ""; asking = .offset }
                Button("Testi contenuti nel file") { strings = true }
            } label: { Image(systemName: "magnifyingglass") }
            Spacer()
            Text("Pagina \(page + 1) di \(pages)").font(.caption).monospacedDigit()
            Spacer()
            if let document, document.isModified {
                Button { document.undo(); revision += 1 } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!document.canUndo)
                Button("Salva", action: save)
            }
            Button { page += 1; found = nil } label: { Image(systemName: "chevron.right") }.disabled(page + 1 >= pages)
        }
        .alert(asking?.rawValue ?? "", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })) {
            TextField(asking == .offset ? "1A40 oppure 0x1A40" : (asking == .hex ? "DE AD BE EF" : "Testo"), text: $input)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("OK") { if let q = asking { answer(q) } }
            Button("Annulla", role: .cancel) {}
        }
        .navigationDestination(isPresented: $strings) {
            HexStringsView(url: url) { at in strings = false; show(at..<(at + 1)) }
        }
        .sheet(item: $editing) { o in
            if let document { HexLineSheet(document: document, offset: o.at, count: Int(min(width, document.size - o.at))) { revision += 1 } }
        }
        .navigationBarBackButtonHidden(document?.isModified == true && revision >= 0)
        .toolbar {
            if document?.isModified == true && revision >= 0 { ToolbarItem(placement: .topBarLeading) { UnsavedBackButton(save: save) } }
        }
        .preference(key: UnsavedChanges.self, value: document?.isModified == true && revision >= 0)
        .task(id: url) {
            do { document = try HexDocument(url: url) } catch { failure = error.localizedDescription }
        }
    }

    private var pages: UInt64 { max(1, ((document?.size ?? 0) + pageSize - 1) / pageSize) }

    private func lineOffsets(_ d: HexDocument) -> [UInt64] {
        let start = page * pageSize
        return Array(stride(from: start, to: min(start + pageSize, d.size), by: Int(width)))
    }

    private func line(_ d: HexDocument, _ at: UInt64) -> AttributedString {
        let b = (try? d.bytes(at: at, count: Int(width))) ?? []
        var head = AttributedString(String(format: "%08llX  ", at))
        head.foregroundColor = .secondary
        var hex = AttributedString(), ascii = AttributedString(" ")
        for i in 0..<Int(width) {
            guard i < b.count else { hex += AttributedString("   "); continue }
            let pos = at + UInt64(i)
            var h = AttributedString(String(format: "%02X", b[i])), a = AttributedString((32...126).contains(b[i]) ? String(UnicodeScalar(b[i])) : "·")
            if d.isChanged(pos) { h.foregroundColor = .orange; a.foregroundColor = .orange } else if b[i] == 0 { h.foregroundColor = .secondary }
            if found?.contains(pos) == true { h.backgroundColor = .yellow.opacity(0.45); a.backgroundColor = .yellow.opacity(0.45) }
            hex += h + AttributedString(i == 3 ? "  " : " ")
            ascii += a
        }
        var out = head + hex + ascii
        out.font = .system(size: fontSize, design: .monospaced)
        return out
    }

    private func show(_ r: Range<UInt64>) {
        page = r.lowerBound / pageSize
        // la riga deve esistere prima di poterci scorrere sopra
        DispatchQueue.main.async { found = r }
    }

    private func answer(_ q: Question) {
        switch q {
        case .offset:
            let clean = input.trimmingCharacters(in: .whitespaces).lowercased()
            guard let at = UInt64(clean.hasPrefix("0x") ? String(clean.dropFirst(2)) : clean, radix: 16), at < document?.size ?? 0 else {
                library.showToast("Posizione non valida"); return
            }
            show(at..<(at + 1))
        case .text:
            guard !input.isEmpty else { return }
            pattern = (Array(input.utf8), true)
            found = nil
            findNext()
        case .hex:
            guard let b = HexDocument.parseHex(input), !b.isEmpty else { library.showToast("Byte non validi"); return }
            pattern = (b, false)
            found = nil
            findNext()
        }
    }

    private func findNext() {
        guard let document, let pattern, !searching else { return }
        let from = found.map { $0.lowerBound + 1 } ?? page * pageSize
        searching = true
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { try document.find(pattern.bytes, from: from, foldCase: pattern.fold) } }.value
            searching = false
            switch r {
            case .success(let at?): show(at..<(at + UInt64(pattern.bytes.count)))
            case .success(nil): library.showToast("Non trovato")
            case .failure(let e): library.errorMessage = e.localizedDescription
            }
        }
    }

    private func save() {
        do {
            try document?.save()
            revision += 1
            library.refresh()
            library.showToast("Salvato")
        } catch { library.errorMessage = error.localizedDescription }
    }
}

private struct HexLineSheet: View {
    let document: HexDocument
    let offset: UInt64
    let count: Int
    let changed: () -> Void
    @State private var hex = ""
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GlassScreen {
                VStack(alignment: .leading, spacing: 12) {
                    GlassFieldLabel("\(count) byte dalla posizione \(String(format: "%08llX", offset))")
                    GlassTextFieldSurface {
                        TextField("", text: $hex).font(.system(.title3, design: .monospaced)).textInputAutocapitalization(.characters).autocorrectionDisabled()
                    }
                    if let b = HexDocument.parseHex(hex) {
                        Text(String(b.map { (32...126).contains($0) ? Character(UnicodeScalar($0)) : "·" })).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    Text("La lunghezza del file non cambia: servono esattamente \(count) byte.").font(.footnote).foregroundStyle(.secondary)
                }
                .glassSection()
                if let failure { GlassErrorText(message: failure) }
                Button("Conferma") {
                    guard let b = HexDocument.parseHex(hex), b.count == count else { failure = "Servono \(count) byte in esadecimale."; return }
                    do { try document.write(b, at: offset); changed(); dismiss() } catch { failure = error.localizedDescription }
                }
                .buttonStyle(LiquidGlassButtonStyle(prominent: true))
            }
            .navigationTitle("Modifica byte").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Annulla") { dismiss() } } }
        }
        .presentationDetents([.medium])
        .onAppear { hex = ((try? document.bytes(at: offset, count: count)) ?? []).map { String(format: "%02X", $0) }.joined(separator: " ") }
    }
}

/// Testi leggibili dentro un file binario.
struct HexStringsView: View {
    let url: URL
    var open: ((UInt64) -> Void)?
    @State private var items: [(offset: UInt64, text: String)]?
    @State private var query = ""

    var body: some View {
        let shown = (items ?? []).filter { query.isEmpty || $0.text.localizedCaseInsensitiveContains(query) }
        List {
            if items == nil { ProgressView().listRowBackground(Color.clear) }
            ForEach(shown, id: \.offset) { s in
                Button { open?(s.offset) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.text).font(.system(.footnote, design: .monospaced)).lineLimit(4)
                        Text(String(format: "%08llX", s.offset)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.glassLine.opacity(0.06))
                .contextMenu { Button("Copia") { UIPasteboard.general.string = s.text } }
            }
        }
        .scrollContentBackground(.hidden)
        .background { AppGlassBackground() }
        .searchable(text: $query, prompt: "Filtra")
        .navigationTitle("Testi (\(shown.count))")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let u = url
            let work = Task.detached { (try? HexDocument.strings(in: u, isCancelled: { Task.isCancelled })) ?? [] }
            items = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        }
    }
}

// MARK: Mach-O

/// Architetture, librerie, firma e diritti di un eseguibile.
struct MachOView: View {
    let url: URL
    @State private var info: MachOInfo?
    @State private var failure: String?
    @State private var index = 0

    var body: some View {
        GlassScreen {
            if let info, info.slices.indices.contains(index) {
                if info.slices.count > 1 {
                    Picker("Architettura", selection: $index) { ForEach(info.slices) { Text($0.architecture).tag($0.id) } }.pickerStyle(.segmented)
                }
                let s = info.slices[index]
                VStack(alignment: .leading, spacing: 14) {
                    GlassSectionHeading(title: s.type, subtitle: "\(s.architecture) · \(Int64(clamping: s.size).byteString)", symbol: "cpu")
                    if !s.platform.isEmpty {
                        GlassDetailRow(title: "Piattaforma", value: "\(s.platform) \(s.minimumOS) o successivo · SDK \(s.sdk)", symbol: "iphone")
                    }
                    if !s.uuid.isEmpty { GlassDetailRow(title: "UUID", value: s.uuid, symbol: "number") }
                    if !s.installName.isEmpty { GlassDetailRow(title: "Nome di installazione", value: s.installName, symbol: "signature") }
                    GlassDetailRow(title: "Firma", value: s.signingIdentifier.isEmpty ? "Non firmato" : s.signingIdentifier + (s.teamIdentifier.isEmpty ? "" : " · \(s.teamIdentifier)"),
                                   symbol: "checkmark.seal")
                    GlassDetailRow(title: "Cifratura App Store", value: s.isEncrypted ? "Sì" : "No", symbol: "lock")
                    if s.hasSwift { GlassDetailRow(title: "Linguaggio", value: "Usa Swift", symbol: "swift") }
                }
                .glassSection()
                list("Librerie collegate", "link", s.libraries)
                list("Percorsi di ricerca", "folder", s.rpaths)
                list("Segmenti", "square.stack.3d.up", s.segments.map { "\($0.name.isEmpty ? "—" : $0.name)  \(Int64(clamping: $0.size).byteString)" })
                if !s.entitlements.isEmpty { list("Diritti (entitlements)", "key", [s.entitlements]) }
            } else if let failure { GlassErrorText(message: failure) }
        }
        .task {
            do { info = try MachOInfo(url: url) } catch { failure = error.localizedDescription }
        }
    }

    @ViewBuilder private func list(_ title: String, _ symbol: String, _ lines: [String]) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                GlassSectionHeading(title: title, symbol: symbol)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                    Text(l).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
            .glassSection()
        }
    }
}

// MARK: Cataloghi di risorse

/// Immagini e colori di un file Assets.car, caricati con le funzioni pubbliche di iOS.
struct AssetCatalogView: View {
    let url: URL
    @State private var bundle: Bundle?
    @State private var names: [String] = []
    @State private var failure: String?
    @State private var query = ""
    @State private var sheet: FileSheet?
    @Environment(LibraryStore.self) private var library

    var body: some View {
        GlassScreen {
            if let failure { GlassErrorText(message: failure) }
            if let bundle {
                let shown = names.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
                GlassStatusPill(title: "\(shown.count) risorse", symbol: "photo.on.rectangle")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 12)], spacing: 14) {
                    ForEach(shown, id: \.self) { n in cell(n, bundle) }
                }
            }
        }
        .searchable(text: $query, prompt: "Cerca una risorsa")
        .fileSheets($sheet)
        .task(id: url) { load() }
    }

    private func cell(_ name: String, _ bundle: Bundle) -> some View {
        let image = UIImage(named: name, in: bundle, compatibleWith: nil)
        let color = image == nil ? UIColor(named: name, in: bundle, compatibleWith: nil) : nil
        return VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(color.map { Color(uiColor: $0) } ?? Color.glassLine.opacity(0.08))
                if let image { Image(uiImage: image).resizable().scaledToFit().padding(8) }
                else if color == nil { Image(systemName: "questionmark").foregroundStyle(.secondary) }
            }
            .frame(height: 92)
            Text(name).font(.caption2).lineLimit(2).multilineTextAlignment(.center)
            if let image { Text("\(Int(image.size.width * image.scale))×\(Int(image.size.height * image.scale))").font(.caption2).foregroundStyle(.secondary) }
        }
        .contextMenu {
            if let image {
                Button { export(image, name, share: true) } label: { Label("Condividi PNG", systemImage: "square.and.arrow.up") }
                Button { export(image, name, share: false) } label: { Label("Salva accanto al file", systemImage: "square.and.arrow.down") }
            }
            Button { UIPasteboard.general.string = name } label: { Label("Copia nome", systemImage: "doc.on.doc") }
        }
    }

    private func load() {
        do {
            names = try AssetCatalogNames.read(url)
            // UIImage(named:) cerca dentro un bundle: se ne prepara uno provvisorio con il solo catalogo
            let b = Workspace.temp.appendingPathComponent("catalogo-\(UUID().uuidString).bundle", isDirectory: true)
            try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: b.appendingPathComponent("Assets.car"))
            let info: [String: Any] = ["CFBundleIdentifier": "izeta.catalogo.\(UUID().uuidString)", "CFBundlePackageType": "BNDL", "CFBundleName": "Catalogo"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: b.appendingPathComponent("Info.plist"))
            guard let made = Bundle(url: b) else { throw ArchiveError.io("Catalogo non apribile.") }
            bundle = made
        } catch { failure = error.localizedDescription }
    }

    private func export(_ image: UIImage, _ name: String, share: Bool) {
        guard let d = image.pngData() else { return }
        let dir = share ? Workspace.temp : (Workspace.isEditable(url) ? url.deletingLastPathComponent() : Workspace.documents)
        let u = FileOps.uniqueURL(dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + ".png"))
        do {
            try d.write(to: u)
            if share { sheet = .share([u]) } else { library.refresh(); library.showToast("Salvato \(u.lastPathComponent)") }
        } catch { library.errorMessage = error.localizedDescription }
    }
}
