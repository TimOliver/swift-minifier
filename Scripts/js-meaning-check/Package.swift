// swift-tools-version: 6.0
import PackageDescription

// The batch helper for the acorn meaning check (DESIGN.md, "Testing", item 3).
// check.mjs builds it once and runs it once over every file it checks: it
// minifies each file with `keepBangComments` off and on and writes both
// outputs to a folder, where the Node side compares them with acorn.
let package = Package(
    name: "js-meaning-check",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(name: "swift-minifier", path: "../.."),
    ],
    targets: [
        .executableTarget(
            name: "js-minify-batch",
            dependencies: [.product(name: "Minifier", package: "swift-minifier")],
            path: "Sources"
        ),
    ]
)
