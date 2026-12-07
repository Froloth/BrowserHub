import ABCDP
import ABChromium
import ABCore
import ABFixtureServer
import ABSystem
import Foundation
import Testing

/// A Chrome started the way a person starts one for remote debugging, outside `ChromiumLauncher`.
struct ExternalChrome {
    var process: ChildProcess
    /// `ws://127.0.0.1:<port>/devtools/browser/<id>`, read from the browser's stderr.
    var webSocketURL: String
    var port: Int

    /// Starts Chrome with `--remote-debugging-port=0`, runs `body`, then kills it and removes its profile.
    static func with(_ body: (Self) async throws -> Void) async throws {
        await ChromeLaunchLimiter.shared.acquire()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ab-ext-\(UUID().uuidString.prefix(8))")
        var started: ChildProcess?
        do {
            let executable = try #require(TestBrowser.executable)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let log = directory.appendingPathComponent("chrome.log").path
            let child = ChildProcess(
                pid: try ProcessSpawner.spawn(
                    SpawnRequest(
                        executable: executable.path,
                        arguments: [
                            "--remote-debugging-port=0",
                            "--user-data-dir=\(directory.appendingPathComponent("profile").path)",
                            "--headless=new", "--no-first-run", "--no-default-browser-check",
                            "--password-store=basic", "--use-mock-keychain", "about:blank"
                        ],
                        environment: ProcessInfo.processInfo.environment,
                        outputPath: log)))
            started = child
            let url = try await waitForDevToolsURL(log: log, process: child)
            let debugPort = try #require(Int(url.split(separator: ":")[2].prefix(while: \.isNumber)))
            try await body(Self(process: child, webSocketURL: url, port: debugPort))
        } catch {
            await cleanUp(started, directory: directory)
            throw error
        }
        await cleanUp(started, directory: directory)
    }

    private static func cleanUp(_ process: ChildProcess?, directory: URL) async {
        if let process {
            process.signal(Signals.kill, group: true)
            _ = try? await process.waitForExit()
        }
        try? FileManager.default.removeItem(at: directory)
        await ChromeLaunchLimiter.shared.release()
    }

    /// Chrome prints `DevTools listening on ws://127.0.0.1:<port>/devtools/browser/<id>` once it listens.
    private static func waitForDevToolsURL(log: String, process: ChildProcess) async throws -> String {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        let marker = "DevTools listening on "
        while clock.now < deadline {
            if let text = try? String(contentsOfFile: log, encoding: .utf8), let range = text.range(of: marker) {
                let line = text[range.upperBound...].prefix { !$0.isWhitespace }
                return String(line)
            }
            if let status = process.exitStatus {
                throw ABError(.engineError, "Chrome exited before listening (\(status))")
            }
            try await clock.sleep(for: .milliseconds(50))
        }
        throw ABError(.timeout, "Chrome did not print its DevTools URL")
    }
}

@Suite(.enabled(if: TestBrowser.executable != nil, "no Chromium-family browser is installed"), .serialized)
struct ExternalConnectIntegrationTests {
    @Test func attachDrivesAPageAndCloseLeavesTheBrowserRunning() async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }

        try await ExternalChrome.with { chrome in
            let browser = try await ExternalBrowserAttacher.connect(
                endpoint: "127.0.0.1:\(chrome.port)", group: TestBrowser.group)
            #expect(browser.isExternal)
            #expect(browser.process == nil)
            #expect(browser.headless)
            #expect(browser.version.product.contains("/"))

            let page = try await browser.activePage()
            _ = try await page.open(try PageURL(parsing: server.url("/spa.html")))
            let text = SnapshotRenderer.text(try await page.snapshot(mode: .interactive))
            #expect(text.contains(#"- button "Push step" @e"#))
            _ = try await page.click(target: .css("#push-btn"))
            let status = try await page.get(property: .text, target: .css("#status"))
            #expect(status.value == "Step 2")

            await browser.close()
            // The browser belongs to whoever started it: closing only disconnects.
            #expect(chrome.process.exitStatus == nil)

            // The page is still there for the next client, here over the browser WebSocket URL.
            let again = try await ExternalBrowserAttacher.connect(
                endpoint: chrome.webSocketURL, group: TestBrowser.group)
            let tabs = try await again.tabs.list()
            #expect(tabs.contains { $0.url.hasSuffix("/spa.html?step=2") })
            await again.close()
            try await Task.sleep(for: .milliseconds(200))
            #expect(chrome.process.exitStatus == nil)
        }
    }

    @Test func discoveryOverLocalhostAndDisconnectWhenTheBrowserQuits() async throws {
        try await ExternalChrome.with { chrome in
            let browser = try await ExternalBrowserAttacher.connect(
                endpoint: "http://localhost:\(chrome.port)", group: TestBrowser.group)
            let version = try await browser.connection.send("Browser.getVersion")
            #expect(version["product"]?.stringValue == browser.version.product)

            chrome.process.signal(Signals.kill, group: true)
            try await withDeadline(.seconds(10), clock: ContinuousClock(), what: "disconnect") {
                await browser.waitUntilDisconnected()
            }
            await #expect(throws: ABError.self) { _ = try await browser.tabs.list() }
            await browser.close()
        }
    }
}
