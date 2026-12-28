// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Rei",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "ReiLogging", targets: ["ReiLogging"]),
        .library(name: "ReiUI", targets: ["ReiUI"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/Innei/MarkdownView.git", revision: "757b6fcc4b3095e84f4c0613f4b98147f49dcd09"),
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.41.0"),
        .package(url: "https://github.com/getsentry/sentry-cocoa.git", exact: "9.38.0"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0"),
    ],
    targets: [
        .target(name: "ReiLogging", dependencies: [.product(name: "Sentry", package: "sentry-cocoa")]),

        // Domain model and storage. Knows nothing about any wire protocol.
        .target(name: "ReiCore"),

        // Transports: WebSocket server/client and a minimal HTTP/1.1 server,
        // all on Network.framework.
        .target(name: "ReiTransport", dependencies: ["ReiCore"]),

        // The protocol-neutral implementation contract shared by OneBot and Milky.
        .target(name: "ReiProtocol", dependencies: ["ReiCore", "ReiTransport", .target(name: "CSilk")]),

        // Peer protocol implementations.
        .target(name: "ReiOneBot", dependencies: ["ReiProtocol"]),
        .target(name: "ReiMilky", dependencies: ["ReiProtocol"]),
        .target(
            name: "ReiBotAPI",
            dependencies: ["ReiProtocol", .product(name: "SwiftProtobuf", package: "swift-protobuf")]),

        // Local Streamable HTTP Model Context Protocol server for driving Rei from AI agents.
        .target(
            name: "ReiMCP",
            dependencies: [
                "ReiCore", "ReiProtocol", "ReiTransport", "ReiLogging",
                .product(name: "MCP", package: "swift-sdk"),
            ]),

        // AppKit user interface.
        .target(
            name: "ReiUI",
            dependencies: [
                "ReiCore", "ReiProtocol", "ReiOneBot", "ReiMilky", "ReiBotAPI", "ReiMCP", "ReiLogging",
                .product(name: "MarkdownView", package: "MarkdownView"),
            ],
            resources: [.copy("Resources/Showcase"), .copy("Resources/Licenses")]
        ),

        .testTarget(
            name: "ReiTests",
            dependencies: [
                "ReiCore", "ReiTransport", "ReiProtocol", "ReiOneBot", "ReiMilky", "ReiBotAPI",
                "ReiMCP", "ReiLogging",
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "Sentry", package: "sentry-cocoa"),
                .target(name: "ReiUI"),
            ],
            resources: [.copy("Resources/nonebot_echo.py")]
        ),
        .target(
            name: "CSilk",
            exclude: ["LICENSE", "NOTICE.md"],
            publicHeadersPath: "include",
            cSettings: [.headerSearchPath("interface"), .headerSearchPath("src")]
        ),
    ]
)
