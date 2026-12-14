// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Dot",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0"),
    ],
    targets: [
        .executableTarget(
            name: "Dot",
            dependencies: ["SwiftTerm"],
            path: "Sources/Dot"
        ),
    ]
)
