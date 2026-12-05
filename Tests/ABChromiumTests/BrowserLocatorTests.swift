import ABChromium
import ABCore
import Testing

@Suite struct BrowserLocatorTests {
    private static let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    private static let edge = "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"

    @Test func explicitPathWins() throws {
        let found = try BrowserLocator.locate(
            explicitPath: "/opt/custom/chrome", environment: [BrowserLocator.environmentKey: "/env/chrome"],
            platform: .macOS, isExecutable: { _ in true })
        #expect(found == BrowserExecutable(path: "/opt/custom/chrome", source: .explicit))
    }

    @Test func environmentBeatsSystemLocations() throws {
        let found = try BrowserLocator.locate(
            explicitPath: nil, environment: [BrowserLocator.environmentKey: "/env/chrome"],
            platform: .macOS, isExecutable: { _ in true })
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
        let found = try BrowserLocator.locate(
            explicitPath: nil, environment: [:], platform: .macOS,
            isExecutable: { $0 == Self.chrome || $0 == Self.edge })
        #expect(found == BrowserExecutable(path: Self.chrome, source: .system))
    }

    @Test func linuxSearchesPathInNameOrder() throws {
        let found = try BrowserLocator.locate(
            explicitPath: nil, environment: ["PATH": "/usr/local/bin:/usr/bin"], platform: .linux,
            isExecutable: { $0 == "/usr/bin/chromium" || $0 == "/usr/bin/chromium-browser" })
        #expect(found == BrowserExecutable(path: "/usr/bin/chromium", source: .system))
    }

    @Test func nothingInstalledIsBrowserNotFoundWithAHint() {
        let error = #expect(throws: ABError.self) {
            try BrowserLocator.locate(explicitPath: nil, environment: [:], platform: .macOS, isExecutable: { _ in false })
        }
        #expect(error?.code == .browserNotFound)
        #expect(error?.hint?.contains(BrowserLocator.environmentKey) == true)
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
        #expect(!arguments.contains { $0.hasPrefix("--remote-debugging-port") })
        #expect(arguments.last == "about:blank")
    }

    @Test func headedOmitsTheHeadlessFlag() {
        #expect(!ChromiumArguments.make(Self.options(headless: false)).contains { $0.hasPrefix("--headless") })
    }

    @Test func neverDisablesTheSandboxOrHidesAutomation() {
        for headless in [true, false] {
            let arguments = ChromiumArguments.make(Self.options(headless: headless))
            #expect(!arguments.contains("--no-sandbox"))
            #expect(!arguments.contains { $0.contains("AutomationControlled") })
        }
    }
}
