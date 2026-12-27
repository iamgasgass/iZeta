import Foundation

/// Nomi delle risorse di un catalogo compilato (Assets.car). Il file è un contenitore "BOMStore":
/// l'albero FACETKEYS elenca i nomi; le immagini si caricano poi con le API pubbliche di UIKit.
enum AssetCatalogNames {
    static func read(_ url: URL) throws -> [String] {
        let d = try Data(contentsOf: url, options: .mappedIfSafe)
        func u32(_ at: Int) -> Int? {
            guard at >= 0, at + 4 <= d.count else { return nil }
            return d[(d.startIndex + at)..<(d.startIndex + at + 4)].reduce(0) { $0 << 8 | Int($1) }
        }
        func u16(_ at: Int) -> Int? {
            guard at >= 0, at + 2 <= d.count else { return nil }
            return Int(d[d.startIndex + at]) << 8 | Int(d[d.startIndex + at + 1])
        }
        guard d.count > 32, d.prefix(8) == Data("BOMStore".utf8), let index = u32(16), let vars = u32(24), let blocks = u32(index) else {
            throw ArchiveError.io("Il file non è un catalogo di immagini compilato.")
        }
        func block(_ id: Int) -> (at: Int, count: Int)? {
            guard id > 0, id < blocks, let at = u32(index + 4 + id * 8), let n = u32(index + 8 + id * 8), n > 0, at + n <= d.count else { return nil }
            return (at, n)
        }
        // elenco delle variabili: numero del blocco e nome
        var tree: Int?
        var pos = vars + 4
        for _ in 0..<min(u32(vars) ?? 0, 256) {
            guard let id = u32(pos), pos + 5 <= d.count else { break }
            let n = Int(d[d.startIndex + pos + 4])
            guard pos + 5 + n <= d.count else { break }
            if d[(d.startIndex + pos + 5)..<(d.startIndex + pos + 5 + n)].elementsEqual("FACETKEYS".utf8) { tree = id }
            pos += 5 + n
        }
        guard let tree, let t = block(tree), d[(d.startIndex + t.at)..<(d.startIndex + t.at + 4)].elementsEqual("tree".utf8),
              var node = u32(t.at + 8) else { return [] }
        // si scende fino alla prima foglia, poi si segue la catena
        var steps = 0
        while let b = block(node), u16(b.at) == 0, let child = u32(b.at + 12), steps < 32 { node = child; steps += 1 }
        var names: [String] = []
        var visited = Set<Int>()
        while let b = block(node), visited.insert(node).inserted {
            for i in 0..<(u16(b.at + 2) ?? 0) {
                guard let keyID = u32(b.at + 12 + i * 8 + 4), let k = block(keyID) else { continue }
                let bytes = d[(d.startIndex + k.at)..<(d.startIndex + k.at + k.count)].prefix { $0 != 0 }
                let name = String(decoding: bytes, as: UTF8.self)
                if !name.isEmpty { names.append(name) }
            }
            guard let next = u32(b.at + 4), next != 0 else { break }
            node = next
        }
        return Array(Set(names)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
