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
        .package(url: "https://github.com/OlehKulykov/PLzmaSDK", revision: "4dbac7ac03ffd7f69ea5b03ec149683a351c37a9"),
    ],
    targets: [
        .target(name: "Engine",
                dependencies: ["SWCompression", "UnrarKit", .product(name: "PLzmaSDK", package: "PLzmaSDK")],
                path: "Sources/Engine"),
        .testTarget(name: "EngineTests", dependencies: ["Engine"], path: "Tests/EngineTests"),
    ]
)
