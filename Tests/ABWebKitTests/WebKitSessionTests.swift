import ABCore
@testable import ABWebKit
import AppKit
import Foundation
import Network
import Testing
import WebKit

@MainActor
@Suite(.serialized)
struct WebKitSessionTests {
    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }

    private func withPage(
        _ html: String, body: (WebKitSession, String) async throws -> Void
    ) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 14, maximumLength: 4096) { data, _, _, _ in
                let redirect = data?.starts(with: "GET /redirect ".utf8) == true
                let headers = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
                    + "Connection: close\r\nContent-Length: \(html.utf8.count)\r\n\r\n"
                let response = redirect
                    ? "HTTP/1.1 302 Found\r\nLocation: /second\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    : headers + html
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
                    connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                }
            }
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        try await eventually { (listener.port?.rawValue ?? 0) > 0 }
        let port = try #require(listener.port?.rawValue)
        let name = UUID().uuidString
        let session = try WebKitHost.shared.open(name, presentation: .offscreen, profile: .privateContext)
        defer { try? WebKitHost.shared.close(name) }
        let base = "http://127.0.0.1:\(port)"
        try await navigate(name, "open", base + "/first")
        try await body(session, base)
    }

    private func navigate(_ name: String, _ action: String, _ argument: String = "") async throws {
        try await Task.detached {
            try WebKitTransport(session: name, expectedGeneration: nil, worlds: WorldStore()).nav(action, argument)
        }.value
    }

    private func click(_ name: String, x: Double = 20, y: Double = 20) async throws {
        try await Task.detached {
            let transport = WebKitTransport(session: name, expectedGeneration: nil, worlds: WorldStore())
            for type in ["mousePressed", "mouseReleased"] {
                _ = try transport.cdp("Input.dispatchMouseEvent", ["type": type, "x": x, "y": y])
            }
        }.value
    }

    private func read(_ expression: String, in view: WKWebView) async throws -> String? {
        try await view.evaluateJavaScript(expression, contentWorld: .defaultClient) as? String
    }

    @Test func navigationReturnsOnTheNewDocument() async throws {
        try await withPage("<title>Navigation</title>") { session, base in
            let view = try session.view()
            #expect(try await read("location.pathname", in: view) == "/first")
            try await navigate(session.name, "back")
            try await navigate(session.name, "navigate", base + "/redirect")
            #expect(try await read("location.pathname", in: view) == "/second")
            try await navigate(session.name, "back")
            #expect(try await read("location.pathname", in: view) == "/first")
            try await navigate(session.name, "forward")
            #expect(try await read("location.pathname", in: view) == "/second")
            try await navigate(session.name, "reload")
            #expect(try await read("location.pathname", in: view) == "/second")
            try await navigate(session.name, "navigate", base + "/second#section")
            #expect(try await read("location.hash", in: view) == "#section")
            try await navigate(session.name, "back")
            #expect(try await read("location.href", in: view) == base + "/second")
        }
    }

    @Test func detachedPopupLoadsAndRestoresOpener() async throws {
        let html = """
        <body style="margin:0">
        <a style="display:block;height:60px" href="/link" target="_blank">Link</a>
        <button style="height:60px;width:100px" onclick="window.open('/popup')">Open</button>
        <script>
        document.title = location.pathname + (window.opener ? ' related' : '');
        if (location.pathname == '/popup') document.querySelector('button').onclick = () => window.close();
        </script>
        """
        try await withPage(html) { session, _ in
            let opener = try session.tab()
            try await eventually { opener.view.title == "/first" }
            try await click(session.name)
            try await eventually { session.tabs.last?.view.title == "/link" }
            let link = try #require(session.tabs.last)
            #expect(link.view.window == nil)
            #expect(link.view.frame.size == NSSize(width: 1280, height: 800))
            #expect(session.selected == opener.id)
            try await click(session.name, y: 80)
            try await eventually { session.tabs.last?.view.title == "/popup related" }
            let popup = try #require(session.tabs.last)
            #expect(session.tabs.count == 3)
            #expect(popup.view.window == nil)
            #expect(popup.view.configuration.websiteDataStore === opener.view.configuration.websiteDataStore)
            try await navigate(session.name, "select_tab", popup.id)
            #expect(popup.view.window === session.window)
            try await click(session.name, y: 80)
            try await eventually { session.tabs.count == 2 }
            #expect(session.selected == opener.id)
            #expect(popup.view.window == nil)
        }
    }

    @Test func humanControlSelectsPopupAndFallsBackWhenOpenerCloses() async throws {
        try await withPage("<title>Opener</title>") { session, _ in
            let opener = try session.tab()
            let other = session.addTab(opener: opener.id)
            try session.control.take(owner: "test")
            let popup = session.addTab(opener: opener.id)
            #expect(session.selected == popup.id)
            #expect(popup.view.window === session.window)
            session.webViewDidClose(opener.view)
            #expect(session.selected == popup.id)
            session.webViewDidClose(popup.view)
            #expect(session.selected == other.id)
            try session.control.release(owner: "test")
        }
    }

    @Test func offscreenDialogsComplete() async throws {
        let html = """
        <script>
        alert('notice');
        document.title = [confirm('continue?') === false, prompt('name?', 'default') === null].join(',');
        </script>
        """
        try await withPage(html) { session, _ in
            try await eventually { session.selectedView?.title == "true,true" }
            #expect(session.lastDialogMessage == "name?")
        }
    }

    @Test func signalsStayClearAfterClick() async throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/signals.html")
        try await withPage(String(contentsOf: fixture, encoding: .utf8)) { session, _ in
            let view = try session.view()
            try await eventually { view.title == "BrowserHub signals" && !view.isLoading }
            let rect = "document.getElementById('go').getBoundingClientRect()"
            let left = try await read("String(\(rect).left)", in: view)
            let top = try await read("String(\(rect).top)", in: view)
            let x = try #require(left.flatMap(Double.init))
            let y = try #require(top.flatMap(Double.init))
            try await click(session.name, x: x + 10, y: y + 10)
            let deadline = ContinuousClock.now + .seconds(6)
            var report = ""
            repeat {
                try await Task.sleep(for: .milliseconds(100))
                report = try await read("document.getElementById('signals').textContent", in: view) ?? ""
            } while !report.contains("click@go:true") && ContinuousClock.now < deadline
            #expect(report.contains("click@go:true"))
            #expect(report.hasPrefix("SIGNALS 0\n"))
        }
    }
}
