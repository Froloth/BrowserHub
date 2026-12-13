import ABChromium
import ABCore
import Foundation
import Testing

@Suite struct BrowserLocatorTests {
    private static let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    private static let edge = "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"

    @Test func explicitPathWins() throws {
        let found = try BrowserLocator.locate(
            explicitPath: "/opt/custom/chrome", environment: [BrowserLocator.environmentKey: "/env/chrome"],
            platform: .macOS) { _ in true }
        #expect(found == BrowserExecutable(path: "/opt/custom/chrome", source: .explicit))
    }

    @Test func environmentBeatsSystemLocations() throws {
        let found = try BrowserLocator.locate(
            explicitPath: nil, environment: [BrowserLocator.environmentKey: "/env/chrome"],
            platform: .macOS) { _ in true }
        #expect(found == BrowserExecutable(path: "/env/chrome", source: .environment))
    }

    @Test func aBrokenExplicitOrEnvironmentPathDoesNotFallThrough() {
        let onlyChrome: (String) -> Bool = { $0 == Self.chrome }
        let explicit = #expect(throws: ABError.self) {
            try BrowserLocator.locate(
                explicitPath: "/missing", environment: [:], platform: .macOS, isExecutable: onlyChrome)
        }
        #expect(explicit?.code == .browserNotFound)
        #expect(throws: ABError.self) {
            try BrowserLocator.locate(
                explicitPath: nil, environment: [BrowserLocator.environmentKey: "/missing"],
                platform: .macOS, isExecutable: onlyChrome)
        }
    }

    @Test func macOSPrefersChromeOverEdge() throws {
        let found = try BrowserLocator.locate(explicitPath: nil, environment: [:], platform: .macOS) { path in
            path == Self.chrome || path == Self.edge
        }
        #expect(found == BrowserExecutable(path: Self.chrome, source: .system))
    }

    @Test func linuxSearchesPathInNameOrder() throws {
        let found = try BrowserLocator.locate(
            explicitPath: nil, environment: ["PATH": "/usr/local/bin:/usr/bin"], platform: .linux
        ) { $0 == "/usr/bin/chromium" || $0 == "/usr/bin/chromium-browser" }
        #expect(found == BrowserExecutable(path: "/usr/bin/chromium", source: .system))
    }

    @Test func nothingInstalledIsBrowserNotFoundWithAHint() {
        let error = #expect(throws: ABError.self) {
            try BrowserLocator.locate(explicitPath: nil, environment: [:], platform: .macOS) { _ in false }
        }
        #expect(error?.code == .browserNotFound)
        #expect(error?.hint?.contains(BrowserLocator.environmentKey) == true)
    }
}

@Suite struct ManagedBrowserLocatorTests {
    private static let managed = "/managed/chrome-linux64/chrome"
    private static let system = "/usr/bin/chromium"
    private static let linuxEnvironment = ["PATH": "/usr/bin"]

    /// A home directory that holds `current.json` (or the given raw bytes) and is removed afterwards.
    private static func withHome<Result>(
        record: String? = nil, _ body: (String) throws -> Result
    ) throws -> Result {
        let name = "ab-locator-\(UUID().uuidString.prefix(8))"
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent("browsers"), withIntermediateDirectories: true)
        if let record {
            try Data(record.utf8).write(to: home.appendingPathComponent("browsers/current.json"))
        }
        return try body(home.path)
    }

    private static func recordJSON(executable: String = managed) throws -> String {
        let record = InstalledBrowserRecord(
            version: "131.0.6778.85", platform: .linux64, executablePath: executable,
            sha256: String(repeating: "0", count: 64), installedAtEpochSeconds: 1)
        return try String(bytes: record.encoded(), encoding: .utf8) ?? ""
    }

    private static func locate(
        explicit: String? = nil, environment: [String: String] = linuxEnvironment, home: String,
        executable: Set<String>
    ) throws -> BrowserExecutable {
        try BrowserLocator.locate(
            explicitPath: explicit, environment: environment, platform: .linux, home: home
        ) { executable.contains($0) }
    }

    @Test func managedBeatsSystemLocations() throws {
        let found = try Self.withHome(record: Self.recordJSON()) { home in
            try Self.locate(home: home, executable: [Self.managed, Self.system])
        }
        #expect(found == BrowserExecutable(path: Self.managed, source: .managed))
    }

    @Test func explicitAndEnvironmentBeatManaged() throws {
        try Self.withHome(record: Self.recordJSON()) { home in
            let all: Set = [Self.managed, Self.system, "/explicit", "/env"]
            let both = [BrowserLocator.environmentKey: "/env"]
            let explicit = try Self.locate(explicit: "/explicit", environment: both, home: home, executable: all)
            #expect(explicit == BrowserExecutable(path: "/explicit", source: .explicit))
            let environment = try Self.locate(
                environment: [BrowserLocator.environmentKey: "/env"], home: home, executable: all)
            #expect(environment == BrowserExecutable(path: "/env", source: .environment))
        }
    }

    @Test func aStaleManagedInstallFallsThroughToTheSystemBrowser() throws {
        let found = try Self.withHome(record: Self.recordJSON()) { home in
            try Self.locate(home: home, executable: [Self.system])
        }
        #expect(found == BrowserExecutable(path: Self.system, source: .system))
    }

    @Test func aMissingOrCorruptRecordFallsThrough() throws {
        for record in [nil, "{not json", "{\"version\":\"1.2.3.4\"}"] {
            let found = try Self.withHome(record: record) { home in
                try Self.locate(home: home, executable: [Self.managed, Self.system])
            }
            #expect(found.source == .system, "record: \(record ?? "none")")
        }
    }

    @Test func theEnvironmentHomeSelectsTheRecordWhenNoHomeIsGiven() throws {
        let found = try Self.withHome(record: Self.recordJSON()) { home in
            let environment = [AppPaths.homeEnvironmentKey: home, "PATH": "/usr/bin"]
            return try BrowserLocator.locate(explicitPath: nil, environment: environment, platform: .linux) { path in
                path == Self.managed
            }
        }
        #expect(found == BrowserExecutable(path: Self.managed, source: .managed))
    }
}

@Suite struct ChromiumArgumentsTests {
    private static func options(headless: Bool) -> ChromiumLaunchOptions {
        ChromiumLaunchOptions(
            executable: BrowserExecutable(path: "/chrome", source: .explicit),
            userDataDirectory: "/profiles/a b", headless: headless, environment: [:])
    }

    @Test func usesThePipeAndTheGivenProfile() {
        let arguments = ChromiumArguments.make(Self.options(headless: true))
        #expect(arguments.contains("--remote-debugging-pipe"))
        #expect(arguments.contains("--user-data-dir=/profiles/a b"))
        #expect(arguments.contains("--headless=new"))
        #expect(arguments.contains("--disable-background-timer-throttling"))
        #expect(arguments.contains("--disable-backgrounding-occluded-windows"))
        #expect(arguments.contains("--disable-renderer-backgrounding"))
        #expect(!arguments.contains { $0.hasPrefix("--remote-debugging-port") })
        #expect(arguments.last == "about:blank")
    }

    @Test func headedOmitsTheHeadlessFlag() {
        #expect(!ChromiumArguments.make(Self.options(headless: false)).contains { $0.hasPrefix("--headless") })
    }

    @Test func neverDisablesTheSandboxAndDisablesAutomationControlled() {
        for headless in [true, false] {
            let arguments = ChromiumArguments.make(Self.options(headless: headless))
            #expect(!arguments.contains("--no-sandbox"))
            #expect(arguments.contains("--disable-blink-features=AutomationControlled"))
            #expect(!arguments.contains { $0.hasPrefix("--user-agent") })
        }
    }
}
