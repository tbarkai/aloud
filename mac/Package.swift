// swift-tools-version: 6.0
import PackageDescription

// Only for `swift test`: install.sh builds the app. Code that needs no AppKit
// is listed here so its tests run without the app.
let package = Package(
    name: "Aloud",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "AloudCore", path: "Sources", sources: ["ReadLink.swift"]),
        .testTarget(name: "AloudTests", dependencies: ["AloudCore"], path: "Tests"),
    ],
    swiftLanguageModes: [.v5]
)
