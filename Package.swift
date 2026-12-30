// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "GlookoClient",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "GlookoClient", targets: ["GlookoClient"]),
        .executable(name: "GlookoCLI", targets: ["GlookoCLI"])
    ],
    dependencies: [
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.36.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.101.0")
    ],
    targets: [
        .target(name: "GlookoClient", dependencies: [
            .product(name: "AsyncHTTPClient", package: "async-http-client"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOHTTP1", package: "swift-nio")
        ]),
        .executableTarget(name: "GlookoCLI", dependencies: [
            "GlookoClient",
            .product(name: "AsyncHTTPClient", package: "async-http-client")
        ]),
        .testTarget(name: "GlookoClientTests", dependencies: ["GlookoClient"])
    ]
)
