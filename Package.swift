// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "swift-minifier",
    products: [
        .library(name: "Minifier", targets: ["Minifier"]),
    ],
    targets: [
        .target(name: "Minifier", path: "Sources"),
        .testTarget(name: "MinifierTests", dependencies: ["Minifier"], path: "Tests"),
    ]
)
