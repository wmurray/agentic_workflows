// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TodoPanel",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "TodoKit"),
        .executableTarget(name: "TodoPanel", dependencies: ["TodoKit"]),
        .testTarget(name: "TodoKitTests", dependencies: ["TodoKit"]),
    ]
)
