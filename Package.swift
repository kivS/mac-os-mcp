// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "mac-os-mcp",
    platforms: [
        .macOS("15.2")
    ],
    products: [
        .executable(name: "mac-os-mcp", targets: ["MacOSMCP"])
    ],
    dependencies: [
        .package(
            url: "https://github.com/modelcontextprotocol/swift-sdk.git",
            from: "0.11.0"
        ),
        .package(
            url: "https://github.com/swift-server/swift-service-lifecycle.git",
            from: "2.8.0"
        ),
        .package(
            url: "https://github.com/apple/swift-log.git",
            from: "1.6.0"
        )
    ],
    targets: [
        .executableTarget(
            name: "MacOSMCP",
            dependencies: [
                .product(name: "MCP", package: "swift-sdk"),
                .product(
                    name: "ServiceLifecycle",
                    package: "swift-service-lifecycle"
                ),
                .product(name: "Logging", package: "swift-log")
            ]
        ),
        .testTarget(
            name: "MacOSMCPTests",
            dependencies: ["MacOSMCP"]
        )
    ]
)
