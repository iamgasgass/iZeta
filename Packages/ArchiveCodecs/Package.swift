// swift-tools-version: 5.9
// Librerie C incluse in iZeta per i formati che i framework di iOS non gestiscono.
// Sorgenti originali e modifiche: vedi README.md.
import PackageDescription

let package = Package(
    name: "ArchiveCodecs",
    products: [
        .library(name: "IZCodecs", targets: ["IZCodecs"]),
    ],
    targets: [
        .target(name: "CLzma",
                path: "Sources/CLzma",
                publicHeadersPath: "include",
                cSettings: [
                    .define("HAVE_CONFIG_H"),
                    .headerSearchPath("."),
                    .headerSearchPath("common"),
                    .headerSearchPath("liblzma/common"),
                    .headerSearchPath("liblzma/check"),
                    .headerSearchPath("liblzma/lz"),
                    .headerSearchPath("liblzma/rangecoder"),
                    .headerSearchPath("liblzma/lzma"),
                    .headerSearchPath("liblzma/delta"),
                    .headerSearchPath("liblzma/simple"),
                ]),
        .target(name: "CZstd", path: "Sources/CZstd", publicHeadersPath: "include"),
        .target(name: "CInflate64", path: "Sources/CInflate64", publicHeadersPath: "include"),
        .target(name: "CArchive",
                dependencies: ["CLzma", "CZstd"],
                path: "Sources/CArchive",
                publicHeadersPath: "include",
                cSettings: [.define("HAVE_CONFIG_H"), .headerSearchPath(".")]),
        .target(name: "IZCodecs",
                dependencies: ["CLzma", "CZstd", "CInflate64", "CArchive"],
                path: "Sources/IZCodecs",
                publicHeadersPath: "include",
                linkerSettings: [.linkedLibrary("z"), .linkedLibrary("bz2"),
                                 .linkedLibrary("iconv", .when(platforms: [.iOS, .macOS]))]),
    ],
    cLanguageStandard: .gnu11
)
