import Foundation

/// Modifica degli ZIP senza ricomprimere: le voci conservate si copiano così come sono (anche se
/// cifrate), quelle eliminate si saltano, i nuovi file si aggiungono in coda. L'originale viene
/// sostituito solo quando il nuovo archivio è completo e riletto.
enum ZipEditor {
    /// Una modifica dell'archivio. I percorsi usano "/" e non hanno barre iniziali o finali.
    enum Change {
        /// Elimina i file indicati e tutto il contenuto delle cartelle indicate.
        case delete(paths: [String])
        /// Rinomina o sposta un file o una cartella.
        case rename(from: String, to: String)
        /// Aggiunge file e cartelle dentro `folder` ("" = radice), sostituendo quelli con lo stesso nome.
        case add(sources: [URL], folder: String, options: CreateOptions)
        case newFolder(path: String)
        case comment(String)
    }

    /// Gli ZIP divisi in parti e quelli dentro un programma autoestraente non si riscrivono sul posto.
    static func canEdit(_ reader: ArchiveReader, at url: URL) -> Bool {
        reader is ZipArchiveReader && ArchiveFormat.sniff(url) == .zip
    }

    static func apply(_ change: Change, to url: URL, encoding: String.Encoding? = nil, progress: ArchiveProgress) throws {
        guard ArchiveFormat.sniff(url) == .zip else { throw ArchiveError.unsupported("modifica di questo archivio") }
        let zip = try ZipReader(url: url, legacyEncoding: encoding)
        let fm = FileManager.default
        let work = Workspace.temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        var keep: (String) -> Bool = { _ in true }
        var newName: (String) -> String? = { _ in nil }
        var added: ZipReader?
        var comment = zip.rawComment

        switch change {
        case .delete(let paths):
            let files = Set(paths)
            let folders = paths.map { $0 + "/" }
            keep = { p in !files.contains(p) && !folders.contains { p.hasPrefix($0) } }

        case .rename(let from, let to):
            let target = ArchiveEntry.normalize(to)
            guard isValid(target), !(target + "/").hasPrefix(from + "/") || target == from else { throw ArchiveError.io("Nome non valido.") }
            let names = zip.entries.map { ArchiveEntry.normalize($0.name) }
            if target != from, names.contains(where: { $0 == target || $0.hasPrefix(target + "/") }) {
                throw ArchiveError.io("Nell'archivio esiste già «\(target)».")
            }
            newName = { p in
                if p == from { return target }
                return p.hasPrefix(from + "/") ? target + p.dropFirst(from.count) : nil
            }

        case .add(let sources, let folder, let options):
            let staged = work.appendingPathComponent("nuovi.zip")
            var o = options
            o.format = .zip
            o.volumeSize = 0
            o.comment = ""
            try ArchiveCreator.create(from: sources, to: staged, options: o, progress: progress.portion(0, 0.6))
            let extra = try ZipReader(url: staged)
            let prefix = folder.isEmpty ? "" : folder + "/"
            let replaced = Set(extra.entries.filter { !$0.isDirectory }.map { prefix + ArchiveEntry.normalize($0.name) })
            keep = { !replaced.contains($0) }
            try rewrite(url, zip: zip, keep: keep, newName: newName, added: extra, addedPrefix: prefix, comment: comment,
                        work: work, progress: progress.portion(0.6, 1))
            return

        case .newFolder(let path):
            let clean = ArchiveEntry.normalize(path)
            guard isValid(clean) else { throw ArchiveError.io("Nome non valido.") }
            if zip.entries.contains(where: { let n = ArchiveEntry.normalize($0.name); return n == clean || n.hasPrefix(clean + "/") }) {
                throw ArchiveError.io("Nell'archivio esiste già «\(clean)».")
            }
            let staged = work.appendingPathComponent("cartella.zip")
            let w = try ZipWriter(url: staged)
            try w.addDirectory(name: clean)
            try w.finish()
            added = try ZipReader(url: staged)

        case .comment(let text):
            comment = Data(text.utf8)
        }
        try rewrite(url, zip: zip, keep: keep, newName: newName, added: added, addedPrefix: "", comment: comment,
                    work: work, progress: progress)
    }

    private static func isValid(_ path: String) -> Bool { !path.isEmpty && path.utf8.count <= 0xFFFF }

    // MARK: Riscrittura

    private static func rewrite(_ url: URL, zip: ZipReader, keep: (String) -> Bool, newName: (String) -> String?,
                                added: ZipReader?, addedPrefix: String, comment: Data, work: URL,
                                progress: ArchiveProgress) throws {
        let result = work.appendingPathComponent("risultato.zip")
        FileManager.default.createFile(atPath: result.path, contents: nil)
        let out = try FileHandle(forWritingTo: result)
        defer { try? out.close() }

        var plan: [(ZipReader, ZipEntryRecord, String?)] = []
        var folders = Set<String>()
        for r in zip.entries {
            let p = ArchiveEntry.normalize(r.name)
            guard keep(p) else { continue }
            if r.isDirectory { folders.insert(p) }
            plan.append((zip, r, newName(p).map { r.isDirectory ? $0 + "/" : $0 }))
        }
        for r in added?.entries ?? [] {
            let p = addedPrefix + ArchiveEntry.normalize(r.name)
            if r.isDirectory && folders.contains(p) { continue }
            plan.append((added!, r, r.isDirectory ? p + "/" : p))
        }

        let total = Double(max(1, plan.reduce(UInt64(0)) { $0 + $1.1.compressedSize }))
        var copied: UInt64 = 0
        var position: UInt64 = 0
        var central = Data()
        for (source, record, name) in plan {
            try progress.check()
            let offset = position
            var flags = record.flags
            var rawName = record.rawName
            if let name {
                rawName = Data(name.utf8)
                flags |= 0x800
            }

            // intestazione locale: stessi campi, nome eventualmente nuovo
            let head = try source.rawBytes(at: record.localHeaderOffset, count: 30)
            var r = ByteReader(head)
            guard try r.u32() == 0x04034b50 else { throw ArchiveError.corrupted("intestazione locale non valida per «\(record.name)»") }
            try r.skip(2)
            let localFlags = try r.u16()
            try r.skip(18)
            let oldNameLength = Int(try r.u16()), extraLength = Int(try r.u16())
            let extraStart = record.localHeaderOffset + 30 + UInt64(oldNameLength)
            var localExtra = extraLength > 0 ? try source.rawBytes(at: extraStart, count: extraLength) : Data()
            let hasZip64 = extraFields(localExtra).contains { $0.tag == 0x0001 }
            if name != nil { localExtra = removing([0x7075], from: localExtra) }
            guard rawName.count <= 0xFFFF else { throw ArchiveError.io("Nome troppo lungo.") }

            var w = ByteWriter()
            w.bytes(head.subdata(in: 0..<6))
            w.u16(name == nil ? localFlags : localFlags | 0x800)
            w.bytes(head.subdata(in: 8..<26))
            w.u16(UInt16(rawName.count))
            w.u16(UInt16(localExtra.count))
            w.bytes(rawName)
            w.bytes(localExtra)
            try out.write(contentsOf: w.data)
            position += UInt64(w.data.count)

            var from = extraStart + UInt64(extraLength)
            var left = record.compressedSize
            while left > 0 {
                try progress.check()
                let n = Int(min(left, 1 << 20))
                try out.write(contentsOf: try source.rawBytes(at: from, count: n))
                from += UInt64(n)
                left -= UInt64(n)
                copied += UInt64(n)
                progress.update(Double(copied) / total, record.name)
            }
            position += record.compressedSize

            // descrittore dei dati, quando CRC e dimensioni non stanno nell'intestazione locale
            if localFlags & 0x8 != 0 {
                var d = ByteWriter()
                d.u32(0x08074b50)
                d.u32(record.crc)
                if hasZip64 || max(record.compressedSize, record.uncompressedSize) > 0xFFFF_FFFF {
                    d.u64(record.compressedSize); d.u64(record.uncompressedSize)
                } else {
                    d.u32(UInt32(truncatingIfNeeded: record.compressedSize)); d.u32(UInt32(truncatingIfNeeded: record.uncompressedSize))
                }
                try out.write(contentsOf: d.data)
                position += UInt64(d.data.count)
            }

            central.append(try centralRecord(record, flags: flags, rawName: rawName, renamed: name != nil, offset: offset))
        }

        let cdStart = position
        try out.write(contentsOf: central)
        try out.write(contentsOf: ZipWriter.endRecords(count: UInt64(plan.count), cdStart: cdStart, cdSize: UInt64(central.count), comment: comment))
        try out.synchronize()
        try out.close()

        // controllo prima di toccare l'originale
        let check = try ZipReader(url: result)
        guard check.entries.count == plan.count else { throw ArchiveError.io("La modifica non è riuscita: l'archivio originale non è stato toccato.") }
        for e in check.entries {
            let signature = try check.rawBytes(at: e.localHeaderOffset, count: 4)
            guard signature == Data([0x50, 0x4B, 0x03, 0x04]) else {
                throw ArchiveError.io("La modifica non è riuscita: l'archivio originale non è stato toccato.")
            }
        }
        progress.update(1)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: result)
    }

    private static func centralRecord(_ rec: ZipEntryRecord, flags: UInt16, rawName: Data, renamed: Bool, offset: UInt64) throws -> Data {
        let limit: UInt64 = 0xFFFF_FFFF
        var zip64 = ByteWriter()
        if rec.uncompressedSize >= limit { zip64.u64(rec.uncompressedSize) }
        if rec.compressedSize >= limit { zip64.u64(rec.compressedSize) }
        if offset >= limit { zip64.u64(offset) }
        var extra = ByteWriter()
        if !zip64.data.isEmpty { extra.u16(0x0001); extra.u16(UInt16(zip64.data.count)); extra.bytes(zip64.data) }
        extra.bytes(removing(renamed ? [0x0001, 0x7075] : [0x0001], from: rec.rawExtra))
        guard extra.data.count <= 0xFFFF else { throw ArchiveError.io("Campi extra troppo lunghi per «\(rec.name)».") }

        var w = ByteWriter()
        w.u32(0x02014b50)
        w.u16(rec.versionMadeBy)
        w.u16(zip64.data.isEmpty ? rec.versionNeeded : max(45, rec.versionNeeded))
        w.u16(flags); w.u16(rec.method)
        w.u16(rec.dosTime); w.u16(rec.dosDate)
        w.u32(rec.crc)
        w.u32(UInt32(min(rec.compressedSize, limit)))
        w.u32(UInt32(min(rec.uncompressedSize, limit)))
        w.u16(UInt16(rawName.count)); w.u16(UInt16(extra.data.count)); w.u16(UInt16(rec.rawComment.count))
        w.u16(0)
        w.u16(rec.internalAttributes)
        w.u32(rec.externalAttributes)
        w.u32(UInt32(min(offset, limit)))
        w.bytes(rawName); w.bytes(extra.data); w.bytes(rec.rawComment)
        return w.data
    }

    private static func extraFields(_ extra: Data) -> [(tag: UInt16, bytes: Data)] {
        var out: [(tag: UInt16, bytes: Data)] = []
        var r = ByteReader(extra)
        while r.remaining >= 4, let tag = try? r.u16(), let n = try? r.u16(), let d = try? r.bytes(Int(n)) { out.append((tag, d)) }
        return out
    }

    private static func removing(_ tags: [UInt16], from extra: Data) -> Data {
        let fields = extraFields(extra)
        guard fields.contains(where: { tags.contains($0.tag) }) else { return extra }
        var w = ByteWriter()
        for f in fields where !tags.contains(f.tag) { w.u16(f.tag); w.u16(UInt16(f.bytes.count)); w.bytes(f.bytes) }
        return w.data
    }
}
