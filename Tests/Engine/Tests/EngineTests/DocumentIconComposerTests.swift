import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import Engine

/// Confronto con le icone vere dell'app File (ritagli di uno screenshot di iPhone, iOS 27):
/// partendo dall'icona ZIP si devono ottenere le icone IPA e APK.
final class DocumentIconComposerTests: XCTestCase {
    private func image(_ name: String) throws -> CGImage {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: "png"))
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
    }

    private func rgba(_ img: CGImage) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: img.width * img.height * 4)
        let ctx = CGContext(data: &px, width: img.width, height: img.height, bitsPerComponent: 8,
                            bytesPerRow: img.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return px
    }

    /// differenza media e massima (0…1) dei pixel della pagina, e quota di pixel diversi
    private func diff(_ a: CGImage, _ b: CGImage) -> (mean: Double, bad: Double) {
        XCTAssertEqual(a.width, b.width); XCTAssertEqual(a.height, b.height)
        let pa = rgba(a), pb = rgba(b)
        var sum = 0.0, n = 0, bad = 0
        for i in stride(from: 0, to: pa.count, by: 4) where pa[i + 3] > 250 && pb[i + 3] > 250 {
            let d = (abs(Double(pa[i]) - Double(pb[i])) + abs(Double(pa[i + 1]) - Double(pb[i + 1]))
                     + abs(Double(pa[i + 2]) - Double(pb[i + 2]))) / 3 / 255
            sum += d; n += 1
            if d > 0.08 { bad += 1 }
        }
        return (sum / Double(max(n, 1)), Double(bad) / Double(max(n, 1)))
    }

    /// salva l'immagine in /tmp/izeta-icons (il workflow la stampa nel log dopo i test)
    /// differenza media nella fascia della scritta (dal 78% al 97% dell'altezza)
    private func labelDiff(_ a: CGImage, _ b: CGImage) -> Double {
        let pa = rgba(a), pb = rgba(b), w = a.width, h = a.height
        var sum = 0.0, n = 0
        for y in Int(Double(h) * 0.78)..<Int(Double(h) * 0.97) {
            for x in Int(Double(w) * 0.08)..<Int(Double(w) * 0.92) {
                let i = (y * w + x) * 4
                guard pa[i + 3] > 250, pb[i + 3] > 250 else { continue }
                sum += abs(Double(pa[i]) - Double(pb[i])) / 255; n += 1
            }
        }
        return sum / Double(max(n, 1))
    }

    /// IoU dei pixel scuri (lettere) nella fascia della scritta
    private func labelOverlap(_ a: CGImage, _ b: CGImage) -> Double {
        let pa = rgba(a), pb = rgba(b), w = a.width, h = a.height
        var inter = 0, union = 0
        for y in Int(Double(h) * 0.78)..<Int(Double(h) * 0.97) {
            for x in Int(Double(w) * 0.08)..<Int(Double(w) * 0.92) {
                let i = (y * w + x) * 4
                guard pa[i + 3] > 250, pb[i + 3] > 250 else { continue }
                let da = Int(pa[i]) < 225, db = Int(pb[i]) < 225
                if da && db { inter += 1 }
                if da || db { union += 1 }
            }
        }
        return union > 0 ? Double(inter) / Double(union) : 0
    }

    private func dump(_ name: String, _ img: CGImage) {
        let dir = URL(fileURLWithPath: "/tmp/izeta-icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let dst = CGImageDestinationCreateWithURL(dir.appendingPathComponent("\(name).png") as CFURL,
                                                        UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dst, img, nil); CGImageDestinationFinalize(dst)
    }

    private let candidates: [DocumentIconComposer.FontSpec] = [-0.4, -0.3, -0.2, -0.1, 0.0, 0.1].flatMap { w in
        [false, true].map { DocumentIconComposer.FontSpec(weight: w, rounded: $0) }
    }

    func testZipRelabelledAsIPAMatchesFiles() throws {
        let zip = try image("files-zip"), target = try image("files-ipa")
        for f in candidates {
            let out = try XCTUnwrap(DocumentIconComposer.compose(base: zip, label: "IPA", style: .zipper, labelFont: f))
            print("IPA etichetta \(f): \(diff(out, target)) IoU \(labelOverlap(out, target))")
        }
        let out = try XCTUnwrap(DocumentIconComposer.compose(base: zip, label: "IPA", style: .zipper))
        dump("composto-ipa", out)
        // lettere: sovrapposizione (IoU) dei pixel scuri della scritta con quelli di "IPA" vero;
        // con "IPA" composto deve essere alta, con "ZIP" originale bassa
        let composed = labelOverlap(out, target), original = labelOverlap(try image("files-zip"), target)
        print("scritta IoU: composta \(composed), ZIP originale \(original)")
        XCTAssertLessThan(labelDiff(out, target), 0.01, "scritta IPA")
        XCTAssertGreaterThan(composed, 0.55, "lettere IPA")
        XCTAssertGreaterThan(composed, original + 0.2, "la scritta deve essere cambiata in IPA")
        let d = diff(out, target)
        XCTAssertLessThan(d.mean, 0.012, "\(d)")
        XCTAssertLessThan(d.bad, 0.02, "\(d)")
    }

    func testZipRelabelledAsZIPIsUnchanged() throws {
        let zip = try image("files-zip")
        let out = try XCTUnwrap(DocumentIconComposer.compose(base: zip, label: "ZIP", style: .zipper))
        let d = diff(out, zip)
        print("ZIP su ZIP: \(d)")
        XCTAssertLessThan(d.mean, 0.012, "\(d)")
        XCTAssertLessThan(d.bad, 0.02, "\(d)")
    }

    func testUnknownTypeMatchesFilesAPK() throws {
        let zip = try image("files-zip"), target = try image("files-apk")
        for f in candidates {
            let out = try XCTUnwrap(DocumentIconComposer.compose(base: zip, label: "APK", style: .unknown, questionFont: f))
            print("APK punto interrogativo \(f): \(diff(out, target))")
            let lab = try XCTUnwrap(DocumentIconComposer.compose(base: zip, label: "APK", style: .unknown, labelFont: f))
            print("APK etichetta \(f): IoU \(labelOverlap(lab, target))")
        }
        let out = try XCTUnwrap(DocumentIconComposer.compose(base: zip, label: "APK", style: .unknown))
        dump("composto-apk", out)
        XCTAssertLessThan(labelDiff(out, target), 0.01, "scritta APK")
        let d = diff(out, target)
        XCTAssertLessThan(d.mean, 0.015, "\(d)")
        XCTAssertLessThan(d.bad, 0.03, "\(d)")
    }
}
