import XCTest
@testable import Engine

/// I tipi per cui iOS su iPhone dà il quadrato grigio non devono mai chiedere l'icona a iOS.
final class IconPolicyTests: XCTestCase {
    private func u(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/\(name)") }

    func testAppPackagesAndUnknownTypesUseGenericDocument() {
        for n in ["App.ipa", "iZeta-unsigned.ipa", "X.IPA", "Loopback.conf", "a.cfg", "b.ini", "file.izetaxyz",
                  "senza-estensione", "x.apk", "Profile.mobileprovision"] {
            XCTAssertTrue(IconPolicy.usesGenericDocument(u(n)), n)
            XCTAssertFalse(IconPolicy.allowsThumbnail(u(n)), n)
        }
    }

    func testKnownTypesAskIOS() {
        for n in ["Archivio.zip", "Foto.jpg", "Documento.pdf", "dati.json", "brano.mp3", "Leggimi.txt", "x.gz"] {
            XCTAssertFalse(IconPolicy.usesGenericDocument(u(n)), n)
        }
        for n in ["Foto.jpg", "Documento.pdf", "Leggimi.txt", "clip.mov"] {
            XCTAssertTrue(IconPolicy.allowsThumbnail(u(n)), n)
        }
        for n in ["Archivio.zip", "brano.mp3"] {
            XCTAssertFalse(IconPolicy.allowsThumbnail(u(n)), n)
        }
    }
}
