@testable import BrowserKit
import Testing

/// `browserctl` words to the `browser` tool or the automated Chrome commands (BH-7.4b, option A).
@Suite struct CommandLineRouteTests {
    @Test func bareWordsOfTheHubKeepTheirMeaning() {
        #expect(CommandLineRoute.resolve([]) == .help)
        #expect(CommandLineRoute.resolve(["--help"]) == .help)
        #expect(CommandLineRoute.resolve(["daemon"]) == .daemon)
        #expect(CommandLineRoute.resolve(["status"]) == .status)
        #expect(CommandLineRoute.resolve(["mcp"]) == .mcp)
        #expect(CommandLineRoute.resolve(["daemon", "status"]) == .automatedChrome(["daemon", "status"]))
        #expect(CommandLineRoute.resolve(["help", "snapshot"]) == .automatedChrome(["help", "snapshot"]))
    }

    /// The calls of `scripts/apple-events-live-check.py`, `compare-mac-cu.py` and `agent-registration-check.py`.
    @Test func scriptFormsStayOnTheBrowserTool() {
        let batch = ["--engine", "apple_events", "--browser", "com.google.Chrome", "--batch"]
        #expect(CommandLineRoute.resolve(batch) == .browser(batch))
        #expect(CommandLineRoute.resolve(["--engine", "devtools", "--batch"]) == .browser(["--engine", "devtools", "--batch"]))
        #expect(CommandLineRoute.resolve(["--batch"]) == .browser(["--batch"]))
        #expect(CommandLineRoute.resolve(["--engine", "devtools", "quit"]) == .browser(["--engine", "devtools", "quit"]))
    }

    @Test func browserActionsGoUnderBrowser() {
        #expect(CommandLineRoute.resolve(["browser", "click", "3"]) == .browser(["click", "3"]))
        #expect(CommandLineRoute.resolve(["browser", "--engine", "automated_chrome", "tabs"])
            == .browser(["--engine", "automated_chrome", "tabs"]))
        #expect(CommandLineRoute.resolve(["browser"]) == .help)
        #expect(CommandLineRoute.resolve(["browser", "page", "--help"]) == .help)
    }

    @Test func otherWordsAreAutomatedChromeCommands() {
        for words in [["open", "https://example.com"], ["click", "@e3"], ["fill", "css=#q", "7"], ["tui"],
                      ["snapshot", "--json"], ["click", "--session", "work", "@e1"], ["no-such-command"]] {
            #expect(CommandLineRoute.resolve(words) == .automatedChrome(words), "\(words)")
        }
    }

    @Test func mixedFormsAreRefusedWithTheRightCall() {
        for action in CommandLineRoute.browserOnlyActions {
            guard case let .usage(message, status) = CommandLineRoute.resolve([action]) else {
                Issue.record("\(action) was not refused"); continue
            }
            #expect(status == 2 && message.contains("browserctl browser \(action)"), "\(action)")
        }
        guard case let .usage(number, numberStatus) = CommandLineRoute.resolve(["click", "--json", "3"]) else {
            Issue.record("click 3 was not refused"); return
        }
        #expect(numberStatus == 2 && number.contains("`browserctl browser click 3`") && number.contains("@eN"))
        guard case let .usage(ref, refStatus) = CommandLineRoute.resolve(["browser", "fill", "@e2", "hi"]) else {
            Issue.record("browser fill @e2 was not refused"); return
        }
        #expect(refStatus == 64 && ref.contains("`browserctl fill @e2 hi`"))
    }

    @Test func aLeadingBackendRunsTheBrowserTool() {
        #expect(CommandLineRoute.resolve(["--backend", "webkit", "--batch"]) == .browser(["--backend", "webkit", "--batch"]))
        #expect(CommandLineRoute.resolve(["browser", "--backend", "chromium", "tabs"]) == .browser(["--backend", "chromium", "tabs"]))
    }
}
