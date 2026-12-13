// swift-tools-version:6.2
import Foundation
import PackageDescription

// The automated Chrome engine (imported from FrolothBrowser in BH-7.1) builds as part of this package from
// BH-7.3 on, and its folders sit in the root `Sources/` and `Tests/` from BH-7.5b on. Its targets keep their Swift 6
// strict settings. Apple's Swift packages, the Froloth-owned TerminalUI and the owner's Swiftail are its only
// dependencies.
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
/// The wire protocol the Mac shares with the BrowserHubMobile iOS app, in its own local package.
let abRemote: Target.Dependency = .product(name: "ABRemote", package: "ABRemote")
let swiftailLib: Target.Dependency = .product(name: "Swiftail", package: "Swiftail")
let swiftailBaseLib: Target.Dependency = .product(name: "SwiftailBase", package: "Swiftail")

/// TerminalUI by URL and tag; `TERMINAL_UI_PATH` points local development at a checkout. No path is committed.
let terminalUIDependency: Package.Dependency = {
    if let path = Context.environment["TERMINAL_UI_PATH"], !path.isEmpty { return .package(path: path) }
    return .package(url: "https://github.com/Froloth/TerminalUI.git", from: "0.2.2")
}()

/// Swiftail, the in-process Tailscale node of `browserctl remote serve`, by URL and version; `SWIFTAIL_PATH` points
/// local development at a checkout. No path is committed.
let swiftailDependency: Package.Dependency = {
    if let path = Context.environment["SWIFTAIL_PATH"], !path.isEmpty { return .package(path: path) }
    return .package(url: "https://github.com/oozoofrog/Swiftail.git", .upToNextMinor(from: "0.1.4"))
}()

/// A target of the imported engine, in its default folder, with the strict settings.
func engineTarget(_ name: String, _ dependencies: [Target.Dependency] = []) -> Target {
    .target(name: name, dependencies: dependencies, swiftSettings: strict)
}
func engineTests(_ name: String, _ dependencies: [Target.Dependency]) -> Target {
    .testTarget(name: name, dependencies: dependencies, swiftSettings: strict)
}

let package = Package(
    name: "BrowserHub",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "browserctl", targets: ["browserctl"]),
        .library(name: "BrowserKit", targets: ["BrowserKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.3"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        terminalUIDependency,
        swiftailDependency,
        .package(path: "Packages/ABRemote"),
    ],
    targets: [
        .target(
            name: "BrowserKit",
            path: "Sources/BrowserKit",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "MenuDesign",
            path: "docs/menu-design/.design-env/generated/apple",
            exclude: ["Assets.xcassets"],
            swiftSettings: [.treatAllWarnings(as: .error)]
        ),
        engineTarget("BrowserHub", ["BrowserKit", "MenuDesign"]),
        engineTests("BrowserHubTests", ["BrowserHub", "BrowserKit"]),
        .executableTarget(
            name: "browserctl",
            dependencies: ["BrowserKit", "BrowserHub", "HubDaemon", "HubRemote", "AutomatedChromeCLI", "ABSystem"],
            path: "Sources/browserctl",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Joins BrowserKit's daemon and the automated Chrome engine. NIO stays below this line: BrowserKit and the
        // `browser` tool never import it.
        .target(
            name: "HubDaemon",
            dependencies: ["BrowserKit", "ABCore", "ABProtocol", "ABChromium", "ABDaemon", "ABSystem", "ABWebKit"],
            path: "Sources/HubDaemon",
            swiftSettings: strict
        ),
        // `browserctl remote`: the paired phone's bridge to the daemon's sessions, with RemoteSudo approval. Swiftail
        // carries it over the tailnet from any network without the system Tailscale app.
        engineTarget(
            "HubRemote",
            [abRemote, "ABClient", "ABCore", "ABProtocol", "ABSystem", nioPosix, swiftailLib, swiftailBaseLib]),
        .testTarget(
            name: "HubRemoteTests",
            dependencies: ["HubRemote", abRemote, "ABCore", "ABProtocol"],
            path: "Tests/HubRemoteTests",
            exclude: ["Fixtures"],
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
        // The WebKit backend of the agent browser plan (AB-02/04): WKWebView on the daemon's main thread.
        engineTarget("ABWebKit", ["ABCore", "BrowserKit"]),
        engineTarget("ABTransport", ["ABCore", nioCore, nioPosix]),
        engineTarget("ABCDP", ["ABCore", "ABTransport", nioCore, nioPosix, nioHTTP1]),
        engineTarget("ABChromium", ["ABCore", "ABCDP", "ABSystem", "ABTransport", nioPosix]),
        engineTarget("ABDaemon", ["ABCore", "ABProtocol", "ABSystem", "ABTransport", "ABChromium", nioCore, nioPosix]),
        engineTarget("ABClient", ["ABCore", "ABProtocol", "ABSystem", "ABTransport", "BrowserKit", nioCore, nioPosix]),
        // The automated Chrome commands at the top level of browserctl (BH-7.4b).
        .target(
            name: "AutomatedChromeCLI",
            dependencies: [
                "ABChromium", "ABClient", "ABCore", "ABProtocol", "ABSystem", "ABTUI", nioPosix,
                terminalUILib, terminalDriverLib,
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: strict
        ),

        // Test support of the engine.
        engineTarget("ABFixtureServer", [nioCore, nioPosix, nioHTTP1]),
        .executableTarget(
            name: "ab-fake-browser", dependencies: ["ABCore"], swiftSettings: strict),

        engineTests("ABCoreTests", ["ABCore"]),
        engineTests("ABWebKitTests", ["ABCore", "ABWebKit"]),
        engineTests("ABProtocolTests", ["ABCore", "ABProtocol"]),
        engineTests("ABCDPTests", ["ABCore", "ABCDP"]),
        engineTests("ABTUITests", ["ABCore", "ABProtocol", "ABTUI", terminalUILib]),
        engineTests(
            "ABDaemonTests",
            ["ABCore", "ABCDP", "ABProtocol", "ABDaemon", "ABSystem", "ABTransport", nioCore, nioPosix]),
        engineTests("ABChromiumTests", ["ABCore", "ABCDP", "ABChromium", "ABSystem", "ABFixtureServer", nioPosix]),
        engineTests(
            "ABEndToEndTests",
            [
                "browserctl", "ab-fake-browser", "ABClient", "ABCore", "ABProtocol", "ABSystem", "ABTUI",
                "ABFixtureServer", nioPosix, terminalUILib, terminalDriverLib,
            ]),
    ]
)
