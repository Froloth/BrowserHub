// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "BrowserHub",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "browserctl", targets: ["browserctl"]),
        .library(name: "BrowserKit", targets: ["BrowserKit"]),
    ],
    targets: [
        .target(
            name: "BrowserKit",
            path: "Sources/BrowserKit",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "browserctl",
            dependencies: ["BrowserKit"],
            path: "Sources/browserctl",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "BrowserKitTests",
            dependencies: ["BrowserKit"],
            path: "Tests/BrowserKitTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
