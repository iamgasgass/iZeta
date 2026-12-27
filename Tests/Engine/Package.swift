// swift-tools-version: 5.9
// Test del motore archivi di iZeta su macOS. `run.sh` copia qui i sorgenti di
// Sources/iZeta/Archive (gli stessi compilati nell'app) e lancia `swift test`.
import PackageDescription

let package = Package(
    name: "EngineTests",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/tsolomko/SWCompression", exact: "4.9.1"),
        .package(url: "https://github.com/abbeycode/UnrarKit", exact: "2.11.0-beta2"),
        .package(url: "https://github.com/kishikawakatsumi/SMBClient", exact: "0.3.1"),
        .package(url: "https://github.com/orlandos-nl/Citadel", exact: "0.12.0"),
        .package(path: "../../Packages/PLzmaSDK"),
        .package(path: "../../Packages/ArchiveCodecs"),
    ],
    targets: [
        .target(name: "Engine",
                dependencies: ["SWCompression", "UnrarKit", "SMBClient", "Citadel", .product(name: "PLzmaSDK", package: "PLzmaSDK"),
                               .product(name: "IZCodecs", package: "ArchiveCodecs")],
                path: "Sources/Engine"),
        .testTarget(name: "EngineTests", dependencies: ["Engine"], path: "Tests/EngineTests",
                    resources: [.copy("Fixtures")]),
    ]
)
