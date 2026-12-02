// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TextFoldIntelligence",
    platforms: [.iOS("27.0"), .macOS("27.0")],
    products: [.library(name: "TextFoldIntelligence", targets: ["TextFoldIntelligence"])],
    targets: [
        .target(name: "TextFoldIntelligence"),
        .testTarget(name: "TextFoldIntelligenceTests", dependencies: ["TextFoldIntelligence"]),
    ]
)
