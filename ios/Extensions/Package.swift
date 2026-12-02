// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TextFoldExtensions",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .target(
            name: "TextFoldSharedImport",
            path: ".",
            exclude: ["Safari", "Share", "Tests", "README.md", "extensions.yml", "AppGroup.entitlements"],
            sources: ["Shared", "Host"]
        ),
        .testTarget(
            name: "TextFoldSharedImportTests",
            dependencies: ["TextFoldSharedImport"],
            path: "Tests",
            exclude: ["capture.test.cjs"]
        )
    ]
)
