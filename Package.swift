// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FormatCraft",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FormatCraftApp", targets: ["FormatCraftApp"])
    ],
    targets: [
        .target(name: "FormatCraftCore"),
        .executableTarget(name: "FormatCraftApp", dependencies: ["FormatCraftCore"]),
        .testTarget(name: "FormatCraftCoreTests", dependencies: ["FormatCraftCore"])
    ]
)
