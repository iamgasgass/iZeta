// swift-tools-version: 5.9
// PLzmaSDK 1.6.2 (https://github.com/OlehKulykov/PLzmaSDK, MIT) incluso in iZeta come pacchetto
// locale, con una correzione: le password con caratteri oltre U+FFFF (emoji) vengono convertite in
// UTF-16 con coppie surrogate, come fa 7-Zip. Vedi PATCHES.md.
import PackageDescription

let package = Package(
    name: "PLzmaSDK",
    products: [
        .library(name: "PLzmaSDK", targets: ["PLzmaSDK"]),
    ],
    targets: [
        .target(name: "libplzma",
                path: "src",
                cSettings: [
                    .define("LIBPLZMA_VERSION_BUILD", to: "1466"),
                    .unsafeFlags(["-fPIC"])
                ],
                cxxSettings: [
                    .define("LIBPLZMA_VERSION_BUILD", to: "1466"),
                    .unsafeFlags(["-fPIC", "-fno-rtti"])
                ]),
        .target(name: "PLzmaSDK",
                dependencies: [.target(name: "libplzma")],
                path: "swift",
                resources: [.copy("../resources/PrivacyInfo.xcprivacy")]),
    ],
    cLanguageStandard: .c11,
    cxxLanguageStandard: .cxx11
)
