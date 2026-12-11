// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Action123",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Action123", targets: ["Action123"])
    ],
    targets: [
        .executableTarget(
            name: "Action123",
            path: "Sources/Action123",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(name: "Action123Tests", dependencies: ["Action123"])
    ]
)
