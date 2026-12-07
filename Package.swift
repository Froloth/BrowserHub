// swift-tools-version: 6.2
import Foundation
import PackageDescription

let strict: [SwiftSetting] = [
    .treatAllWarnings(as: .error),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility")
]

let nioCore: Target.Dependency = .product(name: "NIOCore", package: "swift-nio")
let nioPosix: Target.Dependency = .product(name: "NIOPosix", package: "swift-nio")
let nioHTTP1: Target.Dependency = .product(name: "NIOHTTP1", package: "swift-nio")
let terminalUILib: Target.Dependency = .product(name: "TerminalUI", package: "TerminalUI")
let terminalDriverLib: Target.Dependency = .product(name: "TerminalDriver", package: "TerminalUI")

let terminalUIDependency: Package.Dependency = {
    if let overridePath = Context.environment["TERMINAL_UI_PATH"], !overridePath.isEmpty {
        return .package(path: overridePath)
    }
    if let gitURL = Context.environment["TERMINAL_UI_GIT_URL"], !gitURL.isEmpty {
        return .package(url: gitURL, branch: "main")
    }
    let sibling = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("TerminalUI")
    if FileManager.default.fileExists(atPath: sibling.appendingPathComponent("Package.swift").path) {
        return .package(path: sibling.path)
    }
    let localToolsPath = "/Volumes/eyedisk/develop/tools/TerminalUI"
    if FileManager.default.fileExists(atPath: localToolsPath + "/Package.swift") {
        return .package(path: localToolsPath)
    }
    return .package(url: "https://github.com/Froloth/TerminalUI.git", from: "0.2.0")
}()

let package = Package(
    name: "FrolothBrowser",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "froloth-browser", targets: ["froloth-browser"]),
        .executable(name: "froloth-browserd", targets: ["froloth-browserd"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.3"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        terminalUIDependency
    ],
    targets: [
        // Pure value types. No I/O, no NIO, no platform libc.
        .target(name: "ABCore", swiftSettings: strict),
        .target(name: "ABProtocol", dependencies: ["ABCore"], swiftSettings: strict),

        // Pure browser TUI domain views built on TerminalUI. No I/O, no NIO, no platform libc.
        .target(name: "ABTUI", dependencies: ["ABCore", "ABProtocol", terminalUILib], swiftSettings: strict),

        // Boundary modules.
        .target(name: "ABSystem", swiftSettings: strict),
        .target(name: "ABTransport", dependencies: ["ABCore", nioCore, nioPosix], swiftSettings: strict),
        .target(
            name: "ABCDP",
            dependencies: ["ABCore", "ABTransport", nioCore, nioPosix, nioHTTP1],
            swiftSettings: strict
        ),
        .target(
            name: "ABChromium",
            dependencies: ["ABCore", "ABCDP", "ABSystem", "ABTransport", nioPosix],
            swiftSettings: strict
        ),
        .target(
            name: "ABDaemon",
            dependencies: ["ABCore", "ABProtocol", "ABSystem", "ABTransport", "ABChromium", nioCore, nioPosix],
            swiftSettings: strict
        ),
        .target(
            name: "ABClient",
            dependencies: ["ABCore", "ABProtocol", "ABSystem", "ABTransport", nioCore, nioPosix],
            swiftSettings: strict
        ),
        .target(
            name: "ABMCP",
            dependencies: ["ABCore", "ABProtocol", "ABClient", "ABSystem"],
            swiftSettings: strict
        ),

        .executableTarget(
            name: "froloth-browser",
            dependencies: [
                "ABChromium", "ABClient", "ABCore", "ABMCP", "ABProtocol", "ABSystem", "ABTUI", nioPosix,
                terminalUILib, terminalDriverLib,
                .product(name: "ArgumentParser", package: "swift-argument-parser")
            ],
            swiftSettings: strict
        ),
        .executableTarget(
            name: "froloth-browserd",
            dependencies: ["ABCore", "ABDaemon", "ABSystem"],
            swiftSettings: strict
        ),

        // Test support.
        .target(name: "ABFixtureServer", dependencies: [nioCore, nioPosix, nioHTTP1], swiftSettings: strict),
        .executableTarget(name: "ab-fake-browser", dependencies: ["ABCore"], swiftSettings: strict),

        .testTarget(name: "ABCoreTests", dependencies: ["ABCore"], swiftSettings: strict),
        .testTarget(name: "ABProtocolTests", dependencies: ["ABCore", "ABProtocol"], swiftSettings: strict),
        .testTarget(name: "ABCDPTests", dependencies: ["ABCore", "ABCDP"], swiftSettings: strict),
        .testTarget(
            name: "ABTUITests", dependencies: ["ABCore", "ABProtocol", "ABTUI", terminalUILib],
            swiftSettings: strict),
        .testTarget(
            name: "ABDaemonTests",
            dependencies: ["ABCore", "ABCDP", "ABProtocol", "ABDaemon", "ABSystem", nioCore, nioPosix],
            swiftSettings: strict),
        .testTarget(
            name: "ABMCPTests",
            dependencies: ["ABCore", "ABProtocol", "ABClient", "ABDaemon", "ABMCP", "ABSystem", nioPosix],
            swiftSettings: strict
        ),
        .testTarget(
            name: "ABChromiumTests",
            dependencies: ["ABCore", "ABCDP", "ABChromium", "ABSystem", "ABFixtureServer", nioPosix],
            swiftSettings: strict
        ),
        .testTarget(
            name: "ABEndToEndTests",
            dependencies: [
                "froloth-browser", "froloth-browserd", "ab-fake-browser", "ABCore", "ABProtocol",
                "ABSystem", "ABTUI", "ABFixtureServer", nioPosix, terminalUILib, terminalDriverLib
            ],
            swiftSettings: strict
        )
    ]
)
