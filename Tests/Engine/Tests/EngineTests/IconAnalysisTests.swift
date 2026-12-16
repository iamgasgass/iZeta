import XCTest
import CoreGraphics
import ImageIO
@testable import Engine

/// Ritagli di uno screenshot reale (iPhone, iOS 27): il segnaposto grigio di iOS per cartelle e
/// .ipa deve essere scartato, le icone vere dei documenti no.
final class IconAnalysisTests: XCTestCase {
    private func image(_ name: String) throws -> CGImage {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/device-\(name)", withExtension: "png"))
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
    }

    func testDevicePlaceholdersAreRejected() throws {
        XCTAssertTrue(IconAnalysis.isGenericPlaceholder(try image("folder")))
        XCTAssertTrue(IconAnalysis.isGenericPlaceholder(try image("ipa")))
        // tema scuro: gradiente più marcato; anche senza trasparenza (angoli con lo sfondo)
        XCTAssertTrue(IconAnalysis.isGenericPlaceholder(try image("ipa-dark")))
        XCTAssertTrue(IconAnalysis.isGenericPlaceholder(try image("ipa-dark-opaque")))
    }

    func testStrongVerticalGradientSquareIsRejected() throws {
        let side = 120
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let path = CGPath(roundedRect: CGRect(x: 6, y: 6, width: 108, height: 108), cornerWidth: 24, cornerHeight: 24, transform: nil)
        ctx.addPath(path); ctx.clip()
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: [CGColor(gray: 0.9, alpha: 1), CGColor(gray: 0.1, alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: 114), end: CGPoint(x: 0, y: 6), options: [])
        XCTAssertTrue(IconAnalysis.isGenericPlaceholder(ctx.makeImage()))
    }

    func testGreyPhotoLikeThumbnailIsKept() throws {
        // quadrato grigio con disegni interni (es. foto in bianco e nero): non è il segnaposto
        let side = 64
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for i in 0..<16 {
            ctx.setFillColor(CGColor(gray: i % 2 == 0 ? 0.1 : 0.9, alpha: 1))
            ctx.fill(CGRect(x: i * 4, y: 0, width: 4, height: side))
        }
        XCTAssertFalse(IconAnalysis.isGenericPlaceholder(ctx.makeImage()))
    }

    func testRealDocumentIconsAreKept() throws {
        for n in ["zip", "yaml", "js"] {
            XCTAssertFalse(IconAnalysis.isGenericPlaceholder(try image(n)), n)
        }
    }

    func testColoredSquareIconIsKept() throws {
        // icona quadrata colorata (come quella di un'app o di una cartella di sistema)
        let side = 64
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.3, green: 0.6, blue: 0.95, alpha: 1))
        ctx.fill(CGRect(x: 4, y: 4, width: 56, height: 56))
        XCTAssertFalse(IconAnalysis.isGenericPlaceholder(ctx.makeImage()))
    }

    func testBlankDocumentIsRecognised() throws {
        // pagina bianca vuota che iOS ha dato a iZeta per un .apk (iPhone, iOS 27)
        XCTAssertTrue(IconAnalysis.isBlankDocument(try image("blank")))
        XCTAssertFalse(IconAnalysis.isGenericPlaceholder(try image("blank")))
    }

    func testRealDocumentIconsAreNotBlank() throws {
        for n in ["zip", "yaml", "js", "folder", "ipa"] {
            XCTAssertFalse(IconAnalysis.isBlankDocument(try image(n)), n)
        }
    }
}
