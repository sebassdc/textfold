// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TextFoldImport",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "TextFoldImport", targets: ["TextFoldImport"])],
    targets: [
        .target(name: "TextFoldImport"),
        .testTarget(name: "TextFoldImportTests", dependencies: ["TextFoldImport"]),
    ]
)
