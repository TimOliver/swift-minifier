// swift-tools-version: 6.0
import PackageDescription

// The browser meaning check (DESIGN.md, "Testing", item 3). macOS only: it
// loads each stylesheet and its minified form into WebKit and compares the
// parsed rules.
let package = Package(
    name: "css-meaning-check",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(name: "swift-minifier", path: "../.."),
    ],
    targets: [
        .executableTarget(
            name: "css-meaning-check",
            dependencies: [.product(name: "Minifier", package: "swift-minifier")],
            path: "Sources"
        ),
    ]
)
