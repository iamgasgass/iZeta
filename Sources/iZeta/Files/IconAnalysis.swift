import CoreGraphics

/// Riconosce il segnaposto che iOS restituisce sui dispositivi reali quando non ha un'icona per
/// il tipo (cartelle, .ipa, .conf…): un quadrato arrotondato grigio, pieno, senza disegno, al più
/// con un gradiente verticale (chiaro in alto, scuro in basso; più marcato nel tema scuro).
///
/// Le misure si fanno sul riquadro della parte visibile, non sull'immagine intera: iOS aggiunge
/// margini trasparenti attorno all'icona. Se l'immagine non ha trasparenza e gli angoli hanno un
/// colore uniforme diverso dal centro, quel colore è trattato come sfondo.
/// Valori misurati su un iPhone con iOS 27:
/// - segnaposto: proporzione 1,00, copertura 0,94, saturazione 0,01, gradiente solo verticale;
/// - icone vere dei documenti (ZIP, YAML, JS): proporzione 0,74 (forma di pagina);
/// - icone delle cartelle e delle app: colorate (saturazione alta).
enum IconAnalysis {
    static func isGenericPlaceholder(_ image: CGImage?) -> Bool {
        guard let image, image.width > 0, image.height > 0 else { return false }
        let side = 64
        var px = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &px, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        // proporzioni conservate: un'immagine non quadrata non deve diventare "quadrata"
        let scale = Double(side) / Double(max(image.width, image.height))
        let dw = Double(image.width) * scale, dh = Double(image.height) * scale
        let drawn = CGRect(x: (Double(side) - dw) / 2, y: (Double(side) - dh) / 2, width: dw, height: dh)
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: drawn)

        func rgb(_ x: Int, _ y: Int) -> (Double, Double, Double, Double) {
            let i = (y * side + x) * 4
            let a = Double(px[i + 3]) / 255
            guard a > 0 else { return (0, 0, 0, 0) }
            return (Double(px[i]) / 255 / a, Double(px[i + 1]) / 255 / a, Double(px[i + 2]) / 255 / a, a)
        }
        func dist(_ p: (Double, Double, Double, Double), _ q: (Double, Double, Double, Double)) -> Double {
            max(abs(p.0 - q.0), abs(p.1 - q.1), abs(p.2 - q.2))
        }

        // sfondo opaco negli angoli (immagine senza trasparenza)
        let ix0 = Int(drawn.minX.rounded(.up)), iy0 = Int(drawn.minY.rounded(.up))
        let ix1 = Int(drawn.maxX.rounded(.down)) - 1, iy1 = Int(drawn.maxY.rounded(.down)) - 1
        guard ix1 > ix0, iy1 > iy0 else { return false }
        let corners = [rgb(ix0, iy0), rgb(ix1, iy0), rgb(ix0, iy1), rgb(ix1, iy1)]
        let centre = rgb((ix0 + ix1) / 2, (iy0 + iy1) / 2)
        var background: (Double, Double, Double, Double)?
        if corners.allSatisfy({ $0.3 > 0.95 }), corners.allSatisfy({ dist($0, corners[0]) < 0.04 }),
           dist(centre, corners[0]) > 0.08 {
            background = corners[0]
        }
        func visible(_ x: Int, _ y: Int) -> Bool {
            let p = rgb(x, y)
            guard p.3 > 0.5 else { return false }
            if let background, dist(p, background) < 0.05 { return false }
            return true
        }

        // riquadro della parte visibile
        var x0 = side, y0 = side, x1 = -1, y1 = -1
        for y in 0..<side { for x in 0..<side where visible(x, y) {
            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
        } }
        guard x1 > x0, y1 > y0 else { return true }   // immagine vuota
        let w = x1 - x0 + 1, h = y1 - y0 + 1
        let aspect = Double(w) / Double(h)
        guard aspect > 0.9, aspect < 1.1 else { return false }

        var opaque = 0, saturation = 0.0
        var lumas: [Double] = []
        var rowSpread = 0.0, rows = 0
        // per le righe si esclude il bordo (angoli arrotondati e orlo chiaro)
        let mx0 = x0 + w / 8, mx1 = x1 - w / 8
        for y in y0...y1 {
            var row: [Double] = []
            for x in x0...x1 where visible(x, y) {
                let p = rgb(x, y)
                opaque += 1
                let mx = max(p.0, p.1, p.2), mn = min(p.0, p.1, p.2)
                saturation += mx > 0 ? (mx - mn) / mx : 0
                let l = 0.299 * p.0 + 0.587 * p.1 + 0.114 * p.2
                lumas.append(l)
                if x >= mx0, x <= mx1, y > y0 + h / 8, y < y1 - h / 8 { row.append(l) }
            }
            if row.count > 4 {
                let m = row.reduce(0, +) / Double(row.count)
                rowSpread += (row.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(row.count)).squareRoot()
                rows += 1
            }
        }
        guard opaque > 0 else { return true }
        let coverage = Double(opaque) / Double(w * h)
        let meanSat = saturation / Double(opaque)
        let meanL = lumas.reduce(0, +) / Double(lumas.count)
        let spread = (lumas.reduce(0) { $0 + ($1 - meanL) * ($1 - meanL) } / Double(lumas.count)).squareRoot()
        let horizontal = rows > 0 ? rowSpread / Double(rows) : 1
        // quadrato (non pagina), pieno, senza colore e senza disegni interni (al più un gradiente
        // verticale, che lascia uniforme ogni riga)
        return coverage > 0.85 && meanSat < 0.10 && (spread < 0.16 || horizontal < 0.025)
    }

    /// Riconosce la pagina bianca vuota (documento generico senza disegno né scritta) che iOS dà alle
    /// app per i tipi che non conosce: forma di pagina e interno uniforme, senza segni.
    static func isBlankDocument(_ image: CGImage?) -> Bool {
        guard let image, image.width > 0, image.height > 0 else { return false }
        let side = 96
        var px = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &px, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        let scale = Double(side) / Double(max(image.width, image.height))
        let dw = Double(image.width) * scale, dh = Double(image.height) * scale
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: (Double(side) - dw) / 2, y: (Double(side) - dh) / 2, width: dw, height: dh))
        func luma(_ x: Int, _ y: Int) -> Double? {
            let i = (y * side + x) * 4
            let a = Double(px[i + 3])
            guard a > 200 else { return nil }
            return (0.299 * Double(px[i]) + 0.587 * Double(px[i + 1]) + 0.114 * Double(px[i + 2])) / a
        }
        var x0 = side, y0 = side, x1 = -1, y1 = -1
        for y in 0..<side { for x in 0..<side where px[(y * side + x) * 4 + 3] > 128 {
            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
        } }
        guard x1 > x0, y1 > y0 else { return false }
        let w = Double(x1 - x0 + 1), h = Double(y1 - y0 + 1)
        let aspect = w / h
        guard aspect > 0.6, aspect < 0.86 else { return false }     // forma di pagina, non quadrato

        // interno sotto la piega e lontano dai bordi: deve essere chiaro e senza segni
        var total = 0, marks = 0, sum = 0.0
        let ix0 = x0 + Int(w * 0.10), ix1 = x1 - Int(w * 0.10)
        let iy0 = y0 + Int(h * 0.30), iy1 = y1 - Int(h * 0.05)
        guard ix1 > ix0, iy1 > iy0 else { return false }
        for y in iy0...iy1 {
            var row: [Double] = []
            for x in ix0...ix1 { if let l = luma(x, y) { row.append(l) } }
            guard row.count > 4 else { continue }
            let sorted = row.sorted(), median = sorted[sorted.count / 2]
            for l in row {
                total += 1; sum += l
                if abs(l - median) > 0.06 { marks += 1 }
            }
        }
        guard total > 0 else { return false }
        return sum / Double(total) > 0.80 && Double(marks) / Double(total) < 0.004
    }
}
