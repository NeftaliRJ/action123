// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Action123",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "Action123Core", targets: ["Action123Core"]),
        .executable(name: "Action123", targets: ["Action123"]),
        .executable(name: "Action123MCP", targets: ["Action123MCP"])
    ],
    targets: [
        .target(
            name: "Action123Core",
            path: "Sources/Action123Core",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "Action123",
            dependencies: ["Action123Core"],
            path: "Sources/Action123",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "Action123MCP",
            dependencies: ["Action123Core"],
            path: "Sources/Action123MCP",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "Action123Tests",
            dependencies: ["Action123Core", "Action123MCP"]
        )
    ]
)
