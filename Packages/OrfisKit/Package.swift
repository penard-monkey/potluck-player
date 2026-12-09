// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OrfisKit",
    platforms: [
        .visionOS(.v1),
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(name: "OrfisKit", targets: ["OrfisKit"]),
    ],
    targets: [
        .target(
            name: "OrfisKit",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "OrfisKitTests",
            dependencies: ["OrfisKit"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
