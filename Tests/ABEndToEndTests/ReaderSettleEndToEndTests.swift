import ABFixtureServer
import Foundation
import NIOPosix
import Testing

/// Pages that leave by a form: a search answered with a 302 to an article, a submit handler that calls
/// `location.assign` after the action has returned, and a page with nothing in it.
private enum SubmitPages {
    /// `스위프트`, as the redirect names it.
    static let articlePath = "/wiki/%EC%8A%A4%EC%9C%84%ED%94%84%ED%8A%B8"

    static func start(group: MultiThreadedEventLoopGroup) async throws -> FixtureServer {
        try await FixtureServer.start(group: group) { request in
            switch request.path {
            case "/search-form":
                FixtureResponse(body: page("Search home", form: #"<form action="/search" method="get">"#))
            case "/search":
                if request.query == "q=Swift" {
                    FixtureResponse(status: 302, headers: [("Location", articlePath)], body: "")
                } else {
                    FixtureResponse(status: 404, body: page("Nothing found", form: nil))
                }
            case "/assign-form":
                FixtureResponse(body: page("Assign home", form: assignForm))
            case "/assigned":
                FixtureResponse(body: page("Assigned destination", form: nil))
            case "/empty":
                FixtureResponse(body: "<!doctype html><html><head><title>Empty</title></head><body></body></html>")
            case articlePath:
                FixtureResponse(body: page("Swift language article", form: nil))
            default:
                nil
            }
        }
    }

    /// Waits 300 ms, well after the action's 60 ms settle probe, before it leaves.
    static let assignForm = """
        <form onsubmit="event.preventDefault(); setTimeout(() => location.assign('/assigned'), 300)">
        """

    static func page(_ heading: String, form: String?) -> String {
        let search = form.map { #"\#($0)<input type="search" name="q" aria-label="Search"></form>"# } ?? ""
        return """
            <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(heading)</title></head>
            <body><h1>\(heading)</h1>\(search)<p>Body text of \(heading).</p></body></html>
            """
    }
}

/// #12 against a real Chrome: a form that leaves for another page shows that page in the reader with no
/// `r`, and an empty page ends its reads with the busy mark off.
@Suite(.serialized)
struct ReaderSettleEndToEndTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    /// The URL bar with the busy mark off: `⟳`, the blank busy cell, then the address.
    private static func idleBar(_ address: String) -> String { "⟳   " + address }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func aSearchAnsweredWithARedirectShowsTheArticle() async throws {
        let server = try await SubmitPages.start(group: Self.group)
        defer { Task { await server.stop() } }
        let cli = CLI(browser: .real)
        defer { cli.cleanUp() }
        let tui = try TUITerminal(cli: cli, arguments: [server.url("/search-form")])
        defer { if tui.process.isRunning { tui.process.terminate() } }
        try await tui.waitFor("Body text of Search home")
        // The search box takes Return as a submit: the TUI fills it and presses Enter.
        try tui.type(":fill @e1\r")
        try await tui.waitFor("⏎ submit · esc cancel")
        try tui.type("Swift")
        let submitted = ContinuousClock.now
        try tui.type("\r")
        let shown = try await tui.waitFor("Body text of Swift language article")
        let elapsed = ContinuousClock.now - submitted
        #expect(elapsed <= .seconds(3), "the article took \(elapsed)")
        #expect(shown.contains("# Swift language article"))
        #expect(!shown.contains("the page has no content yet"))
        try await tui.waitFor(Self.idleBar(server.url("/wiki/스위프트")))
        try tui.type("q")
        try await tui.waitFor(nil)
        #expect(tui.process.terminationStatus == 0)
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func aSubmitHandlerThatAssignsTheLocationShowsTheDestination() async throws {
        let server = try await SubmitPages.start(group: Self.group)
        defer { Task { await server.stop() } }
        let cli = CLI(browser: .real)
        defer { cli.cleanUp() }
        let tui = try TUITerminal(cli: cli, arguments: [server.url("/assign-form")])
        defer { if tui.process.isRunning { tui.process.terminate() } }
        try await tui.waitFor("Body text of Assign home")
        try tui.type(":fill @e1\r")
        try await tui.waitFor("⏎ submit · esc cancel")
        let submitted = ContinuousClock.now
        try tui.type("go\r")
        let shown = try await tui.waitFor("Body text of Assigned destination")
        let elapsed = ContinuousClock.now - submitted
        #expect(elapsed <= .seconds(3), "the destination took \(elapsed)")
        #expect(shown.contains("# Assigned destination"))
        try await tui.waitFor(Self.idleBar(server.url("/assigned")))
        try tui.type("q")
        try await tui.waitFor(nil)
        #expect(tui.process.terminationStatus == 0)
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func blankAndEmptyPagesEndTheirReadsWithTheBusyMarkOff() async throws {
        let server = try await SubmitPages.start(group: Self.group)
        defer { Task { await server.stop() } }
        let cli = CLI(browser: .real)
        defer { cli.cleanUp() }
        let tui = try TUITerminal(cli: cli, arguments: ["about:blank"])
        defer { if tui.process.isRunning { tui.process.terminate() } }
        // The bar reads about:blank before the first read as well; the empty pane comes with the read.
        try await tui.waitFor("the page has no content yet")
        let blank = try await tui.waitFor(Self.idleBar("about:blank"))
        #expect(blank.contains("the page has no content yet"))
        // An http page with an empty body is read again at most three times, then left as it is.
        let opened = ContinuousClock.now
        try tui.type("o" + server.url("/empty") + "\r")
        let empty = try await tui.waitFor(Self.idleBar(server.url("/empty")))
        let elapsed = ContinuousClock.now - opened
        #expect(elapsed <= .seconds(6), "the empty page took \(elapsed)")
        #expect(empty.contains("the page has no content yet"))
        #expect(tui.process.isRunning)
        try tui.type("q")
        try await tui.waitFor(nil)
        #expect(tui.process.terminationStatus == 0)
    }
}
