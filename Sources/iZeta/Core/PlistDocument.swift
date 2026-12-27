import Foundation

/// Valore di una property list (o di un JSON), modificabile nodo per nodo.
indirect enum PlistValue: Equatable {
    case dictionary([Entry])
    case array([PlistValue])
    case string(String)
    case integer(Int64)
    case real(Double)
    case bool(Bool)
    case date(Date)
    case data(Data)
    /// Solo JSON.
    case null

    struct Entry: Equatable { var key: String; var value: PlistValue }

    enum Kind: String, CaseIterable, Identifiable {
        case dictionary, array, string, integer, real, bool, date, data, null
        var id: String { rawValue }
        var label: String {
            switch self {
            case .dictionary: return "Dizionario"
            case .array: return "Elenco"
            case .string: return "Testo"
            case .integer: return "Numero intero"
            case .real: return "Numero decimale"
            case .bool: return "Sì/No"
            case .date: return "Data"
            case .data: return "Dati"
            case .null: return "Nullo"
            }
        }
        var symbol: String {
            switch self {
            case .dictionary: return "curlybraces"
            case .array: return "list.number"
            case .string: return "textformat"
            case .integer, .real: return "number"
            case .bool: return "switch.2"
            case .date: return "calendar"
            case .data: return "01.square"
            case .null: return "circle.slash"
            }
        }
        var emptyValue: PlistValue {
            switch self {
            case .dictionary: return .dictionary([])
            case .array: return .array([])
            case .string: return .string("")
            case .integer: return .integer(0)
            case .real: return .real(0)
            case .bool: return .bool(false)
            case .date: return .date(Date())
            case .data: return .data(Data())
            case .null: return .null
            }
        }
    }

    var kind: Kind {
        switch self {
        case .dictionary: return .dictionary
        case .array: return .array
        case .string: return .string
        case .integer: return .integer
        case .real: return .real
        case .bool: return .bool
        case .date: return .date
        case .data: return .data
        case .null: return .null
        }
    }

    var isContainer: Bool { kind == .dictionary || kind == .array }
    var childCount: Int {
        switch self {
        case .dictionary(let d): return d.count
        case .array(let a): return a.count
        default: return 0
        }
    }

    /// Testo mostrato nell'elenco e usato per la modifica.
    var text: String {
        switch self {
        case .dictionary(let d): return d.count == 1 ? "1 elemento" : "\(d.count) elementi"
        case .array(let a): return a.count == 1 ? "1 elemento" : "\(a.count) elementi"
        case .string(let s): return s
        case .integer(let i): return String(i)
        case .real(let r): return String(r)
        case .bool(let b): return b ? "Sì" : "No"
        case .date(let d): return ISO8601DateFormatter().string(from: d)
        case .data(let d): return d.map { String(format: "%02x", $0) }.joined()
        case .null: return "null"
        }
    }

    /// Valore dello stesso tipo letto da un testo; nil se il testo non è valido.
    static func parse(_ text: String, as kind: Kind) -> PlistValue? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .string: return .string(text)
        case .integer: return Int64(t).map { .integer($0) }
        case .real: return Double(t.replacingOccurrences(of: ",", with: ".")).map { .real($0) }
        case .bool:
            if ["sì", "si", "true", "yes", "1"].contains(t.lowercased()) { return .bool(true) }
            return ["no", "false", "0"].contains(t.lowercased()) ? .bool(false) : nil
        case .date: return ISO8601DateFormatter().date(from: t).map { .date($0) }
        case .data:
            let hex = t.filter { !$0.isWhitespace && $0 != "<" && $0 != ">" }
            guard hex.count % 2 == 0, hex.allSatisfy(\.isHexDigit) else { return nil }
            var out = Data()
            var i = hex.startIndex
            while i < hex.endIndex {
                let j = hex.index(i, offsetBy: 2)
                guard let b = UInt8(hex[i..<j], radix: 16) else { return nil }
                out.append(b)
                i = j
            }
            return .data(out)
        case .null: return .null
        case .dictionary, .array: return nil
        }
    }

    /// Conversione a un altro tipo, conservando il contenuto quando ha senso.
    func converted(to kind: Kind) -> PlistValue {
        if kind == self.kind { return self }
        switch (self, kind) {
        case (.dictionary(let d), .array): return .array(d.map(\.value))
        case (.array(let a), .dictionary): return .dictionary(a.enumerated().map { Entry(key: String($0.offset), value: $0.element) })
        case (.integer(let i), .real): return .real(Double(i))
        case (.integer(let i), .bool): return .bool(i != 0)
        case (.bool(let b), .integer): return .integer(b ? 1 : 0)
        case (.real(let r), .integer): return Int64(exactly: r.rounded()).map { .integer($0) } ?? .integer(0)
        case (.string(let s), .data): return .data(Data(s.utf8))
        case (.data(let d), .string): return .string(String(decoding: d, as: UTF8.self))
        case (_, .dictionary), (_, .array): return kind.emptyValue
        default: return isContainer ? kind.emptyValue : (PlistValue.parse(text, as: kind) ?? kind.emptyValue)
        }
    }

    // MARK: Conversione da e verso Foundation

    init(foundation obj: Any) {
        switch obj {
        case let d as [String: Any]:
            self = .dictionary(d.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map { Entry(key: $0, value: PlistValue(foundation: d[$0]!)) })
        case let a as [Any]: self = .array(a.map(PlistValue.init(foundation:)))
        case let s as String: self = .string(s)
        case let d as Date: self = .date(d)
        case let d as Data: self = .data(d)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { self = .bool(n.boolValue) }
            else if CFNumberIsFloatType(n) { self = .real(n.doubleValue) }
            else { self = .integer(n.int64Value) }
        case is NSNull: self = .null
        default: self = .string(String(describing: obj))
        }
    }

    var foundation: Any {
        switch self {
        case .dictionary(let d): return Dictionary(d.map { ($0.key, $0.value.foundation) }, uniquingKeysWith: { $1 })
        case .array(let a): return a.map(\.foundation)
        case .string(let s): return s
        case .integer(let i): return NSNumber(value: i)
        case .real(let r): return NSNumber(value: r)
        case .bool(let b): return NSNumber(value: b)
        case .date(let d): return d
        case .data(let d): return d
        case .null: return NSNull()
        }
    }

    // MARK: Accesso per percorso (indici dei figli dalla radice)

    func value(at path: [Int]) -> PlistValue? {
        guard let i = path.first else { return self }
        switch self {
        case .dictionary(let d): return d.indices.contains(i) ? d[i].value.value(at: Array(path.dropFirst())) : nil
        case .array(let a): return a.indices.contains(i) ? a[i].value(at: Array(path.dropFirst())) : nil
        default: return nil
        }
    }

    mutating func update(at path: [Int], _ change: (inout PlistValue) -> Void) {
        guard let i = path.first else { change(&self); return }
        let rest = Array(path.dropFirst())
        switch self {
        case .dictionary(var d):
            guard d.indices.contains(i) else { return }
            d[i].value.update(at: rest, change)
            self = .dictionary(d)
        case .array(var a):
            guard a.indices.contains(i) else { return }
            a[i].update(at: rest, change)
            self = .array(a)
        default: break
        }
    }

    /// Aggiunge un figlio; nei dizionari la chiave viene resa unica.
    mutating func append(_ value: PlistValue, key: String = "Nuovo elemento") {
        switch self {
        case .dictionary(var d):
            var k = key, n = 2
            while d.contains(where: { $0.key == k }) { k = "\(key) \(n)"; n += 1 }
            d.append(Entry(key: k, value: value))
            self = .dictionary(d)
        case .array(var a): a.append(value); self = .array(a)
        default: break
        }
    }

    mutating func remove(at index: Int) {
        switch self {
        case .dictionary(var d) where d.indices.contains(index): d.remove(at: index); self = .dictionary(d)
        case .array(var a) where a.indices.contains(index): a.remove(at: index); self = .array(a)
        default: break
        }
    }

    /// Cambia la chiave di un figlio. Falso se la chiave esiste già.
    mutating func renameKey(at index: Int, to key: String) -> Bool {
        guard case .dictionary(var d) = self, d.indices.contains(index) else { return false }
        if d[index].key == key { return true }
        if d.contains(where: { $0.key == key }) { return false }
        d[index].key = key
        self = .dictionary(d)
        return true
    }

    mutating func moveChild(from: Int, to: Int) {
        guard case .array(var a) = self, a.indices.contains(from), a.indices.contains(to) else { return }
        a.insert(a.remove(at: from), at: to)
        self = .array(a)
    }
}

/// Property list o JSON con il suo formato, che viene conservato al salvataggio.
struct PlistDocument {
    enum Format: String, CaseIterable, Identifiable {
        case xml, binary, json
        var id: String { rawValue }
        var label: String {
            switch self {
            case .xml: return "Plist XML"
            case .binary: return "Plist binaria"
            case .json: return "JSON"
            }
        }
    }

    var root: PlistValue
    var format: Format
    /// Vero per i contenuti estratti da un file firmato (profili di provisioning): non si possono riscrivere.
    var readOnly = false

    init(root: PlistValue, format: Format) { self.root = root; self.format = format }

    init(data: Data) throws {
        // prima JSON: "{}" sarebbe valido anche come vecchia property list testuale
        if let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            root = PlistValue(foundation: obj)
            format = .json
            return
        }
        var f = PropertyListSerialization.PropertyListFormat.xml
        if let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: &f), !(obj is String) {
            root = PlistValue(foundation: obj)
            format = f == .binary ? .binary : .xml
            // il vecchio formato testuale di NeXT si legge ma non si può riscrivere: si salva in XML
            return
        }
        if let a = data.range(of: Data("<?xml".utf8)), let b = data.range(of: Data("</plist>".utf8), in: a.lowerBound..<data.endIndex),
           let obj = try? PropertyListSerialization.propertyList(from: data[a.lowerBound..<b.upperBound], options: [], format: nil) {
            root = PlistValue(foundation: obj)
            format = .xml
            readOnly = true
            return
        }
        throw ArchiveError.io("Il file non è una property list né un JSON valido.")
    }

    func data() throws -> Data {
        let obj = root.foundation
        if format == .json {
            guard JSONSerialization.isValidJSONObject(obj) || !root.isContainer else {
                throw ArchiveError.io("JSON non può contenere date o dati binari.")
            }
            return try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        }
        guard PropertyListSerialization.propertyList(obj, isValidFor: format == .binary ? .binary : .xml) else {
            throw ArchiveError.io("Una property list non può contenere valori nulli.")
        }
        return try PropertyListSerialization.data(fromPropertyList: obj, format: format == .binary ? .binary : .xml, options: 0)
    }
}
