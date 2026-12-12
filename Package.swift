// swift-tools-version:6.2
import Foundation
import PackageDescription

// The automated Chrome engine (`froloth-browser/`, imported in BH-7.1) builds as part of this package from
// BH-7.3 on: its targets keep their folders and their Swift 6 strict settings. Apple's Swift packages and the
// Froloth-owned TerminalUI are its only dependencies.
let strict: [SwiftSetting] = [
    .treatAllWarnings(as: .error),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let nioCore: Target.Dependency = .product(name: "NIOCore", package: "swift-nio")
let nioPosix: Target.Dependency = .product(name: "NIOPosix", package: "swift-nio")
let nioHTTP1: Target.Dependency = .product(name: "NIOHTTP1", package: "swift-nio")
let terminalUILib: Target.Dependency = .product(name: "TerminalUI", package: "TerminalUI")
let terminalDriverLib: Target.Dependency = .product(name: "TerminalDriver", package: "TerminalUI")

/// TerminalUI by URL and tag; `TERMINAL_UI_PATH` points local development at a checkout. No path is committed.
let terminalUIDependency: Package.Dependency = {
    if let path = Context.environment["TERMINAL_UI_PATH"], !path.isEmpty { return .package(path: path) }
    return .package(url: "https://github.com/Froloth/TerminalUI.git", from: "0.2.2")
}()

/// A target of the imported engine: its folder under `froloth-browser/` and the strict settings.
func engineTarget(_ name: String, _ dependencies: [Target.Dependency] = []) -> Target {
    .target(name: name, dependencies: dependencies, path: "froloth-browser/Sources/\(name)", swiftSettings: strict)
}
func engineTests(_ name: String, _ dependencies: [Target.Dependency]) -> Target {
    .testTarget(name: name, dependencies: dependencies, path: "froloth-browser/Tests/\(name)", swiftSettings: strict)
}

let package = Package(
    name: "BrowserHub",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "browserctl", targets: ["browserctl"]),
        .library(name: "BrowserKit", targets: ["BrowserKit"]),
        // Until BH-7.4 moves its commands into browserctl.
        .executable(name: "froloth-browser", targets: ["froloth-browser"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.3"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        terminalUIDependency,
    ],
    targets: [
        .target(
            name: "BrowserKit",
            path: "Sources/BrowserKit",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "browserctl",
            dependencies: ["BrowserKit", "HubDaemon"],
            path: "Sources/browserctl",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Joins BrowserKit's daemon and the automated Chrome engine. NIO stays below this line: BrowserKit and the
        // `browser` tool never import it.
        .target(
            name: "HubDaemon",
            dependencies: ["BrowserKit", "ABCore", "ABProtocol", "ABChromium", "ABDaemon", "ABSystem"],
            path: "Sources/HubDaemon",
            swiftSettings: strict
        ),
        .testTarget(
            name: "BrowserKitTests",
            dependencies: ["BrowserKit"],
            path: "Tests/BrowserKitTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "HubDaemonTests",
            dependencies: ["BrowserKit", "HubDaemon", "ABCore", "ABProtocol", "ABChromium", "ABDaemon"],
            path: "Tests/HubDaemonTests",
            swiftSettings: strict
        ),

        // The automated Chrome engine. Pure value types first, then the boundary modules.
        engineTarget("ABCore"),
        engineTarget("ABProtocol", ["ABCore"]),
        engineTarget("ABTUI", ["ABCore", "ABProtocol", terminalUILib]),
        engineTarget("ABSystem"),
        engineTarget("ABTransport", ["ABCore", nioCore, nioPosix]),
        engineTarget("ABCDP", ["ABCore", "ABTransport", nioCore, nioPosix, nioHTTP1]),
        engineTarget("ABChromium", ["ABCore", "ABCDP", "ABSystem", "ABTransport", nioPosix]),
        engineTarget("ABDaemon", ["ABCore", "ABProtocol", "ABSystem", "ABTransport", "ABChromium", nioCore, nioPosix]),
        engineTarget("ABClient", ["ABCore", "ABProtocol", "ABSystem", "ABTransport", "BrowserKit", nioCore, nioPosix]),
        engineTarget("ABMCP", ["ABCore", "ABProtocol", "ABClient", "ABSystem"]),
        .executableTarget(
            name: "froloth-browser",
            dependencies: [
                "ABChromium", "ABClient", "ABCore", "ABMCP", "ABProtocol", "ABSystem", "ABTUI", nioPosix,
                terminalUILib, terminalDriverLib,
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "froloth-browser/Sources/froloth-browser",
            swiftSettings: strict
        ),

        // Test support of the engine.
        engineTarget("ABFixtureServer", [nioCore, nioPosix, nioHTTP1]),
        .executableTarget(
            name: "ab-fake-browser", dependencies: ["ABCore"], path: "froloth-browser/Sources/ab-fake-browser",
            swiftSettings: strict),

        engineTests("ABCoreTests", ["ABCore"]),
        engineTests("ABProtocolTests", ["ABCore", "ABProtocol"]),
        engineTests("ABCDPTests", ["ABCore", "ABCDP"]),
        engineTests("ABTUITests", ["ABCore", "ABProtocol", "ABTUI", terminalUILib]),
        engineTests(
            "ABDaemonTests",
            ["ABCore", "ABCDP", "ABProtocol", "ABDaemon", "ABSystem", "ABTransport", nioCore, nioPosix]),
        engineTests("ABMCPTests", ["ABCore", "ABProtocol", "ABClient", "ABDaemon", "ABMCP", "ABSystem", nioPosix]),
        engineTests("ABChromiumTests", ["ABCore", "ABCDP", "ABChromium", "ABSystem", "ABFixtureServer", nioPosix]),
        engineTests(
            "ABEndToEndTests",
            [
                "browserctl", "froloth-browser", "ab-fake-browser", "ABCore", "ABProtocol", "ABSystem", "ABTUI",
                "ABFixtureServer", nioPosix, terminalUILib, terminalDriverLib,
            ]),
    ]
)
