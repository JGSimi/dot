// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Dot",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.0"),
    ],
    targets: [
        .executableTarget(
            name: "Dot",
            dependencies: ["SwiftTerm", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Dot"
        ),
        .testTarget(name: "DotTests", dependencies: ["Dot"]),
    ]
)
