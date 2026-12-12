import ABChromium
import ABCore
import ABFixtureServer
import Foundation
import Testing

@Suite(.enabled(if: TestBrowser.executable != nil, "no Chromium-family browser is installed"), .serialized)
struct StorageAndTransferIntegrationTests {
    @Test func cookiesAreListedSetDeletedAndCleared() async throws {
        try await withPage("/state.html") { page, server in
            let initial = try await page.cookies()
            let serverCookie = try #require(initial.first { $0.name == "server_token" })
            #expect(serverCookie.value == "srv-secret-42")
            #expect(serverCookie.httpOnly)
            #expect(serverCookie.sameSite == .lax)
            #expect(serverCookie.expires == nil)

            try await page.setCookie(CookieSpec(name: "theme", value: Redacted("dark")))
            var scoped = CookieSpec(name: "other", value: Redacted("x"))
            scoped.url = server.url("/", host: "localhost")
            scoped.path = "/"
            try await page.setCookie(scoped)
            var rejected = CookieSpec(name: "bad", value: Redacted("x"))
            rejected.sameSite = .noRestriction
            let error = await #expect(throws: ABError.self) { try await page.setCookie(rejected) }
            #expect(error?.code == .actionFailed)

            let names = Set(try await page.cookies().map(\.name))
            #expect(names == ["server_token", "theme", "other"])
            let visible = try await page.eval(expression: "document.cookie").value.stringValue ?? ""
            #expect(visible == "theme=dark")

            try await page.deleteCookies(name: "theme", url: nil, domain: nil, path: nil)
            #expect(try await page.cookies().contains { $0.name == "theme" } == false)
            try await page.clearCookies()
            #expect(try await page.cookies().isEmpty)
        }
    }

    @Test func webStorageWorksOnBothAreasAndRejectsOpaqueOrigins() async throws {
        try await withPage("/state.html") { page, _ in
            _ = try await page.eval(expression: "localStorage.setItem('page', 'set by page'); true")
            _ = try await page.webStorage(.set(key: "token", value: Redacted("abc\n\"quoted\"")), scope: .local)
            let listed = try await page.webStorage(.list, scope: .local)
            #expect(listed.origin.hasPrefix("http://127.0.0.1:"))
            let sorted = (listed.entries ?? []).sorted { $0.key < $1.key }
            #expect(sorted == [
                StorageEntry(key: "page", value: "set by page"), StorageEntry(key: "token", value: "abc\n\"quoted\"")
            ])
            #expect(try await page.webStorage(.get(key: "token"), scope: .local).value == "abc\n\"quoted\"")
            let missing = await #expect(throws: ABError.self) {
                try await page.webStorage(.get(key: "nope"), scope: .local)
            }
            #expect(missing?.code == .targetNotFound)

            _ = try await page.webStorage(.set(key: "tab", value: Redacted("one")), scope: .session)
            let sessionEntries = try await page.webStorage(.list, scope: .session).entries
            #expect(sessionEntries == [StorageEntry(key: "tab", value: "one")])
            #expect(try await page.eval(expression: "sessionStorage.getItem('tab')").value == .string("one"))
            #expect(try await page.webStorage(.delete(key: "tab"), scope: .session).removed == 1)
            #expect(try await page.webStorage(.delete(key: "tab"), scope: .session).removed == 0)
            #expect(try await page.webStorage(.clear, scope: .local).removed == 2)
            #expect(try await page.eval(expression: "localStorage.length").value == .number(0))

            _ = try await page.open(try PageURL(parsing: "about:blank"))
            let opaque = await #expect(throws: ABError.self) { try await page.webStorage(.list, scope: .local) }
            #expect(opaque?.code == .actionFailed)
            #expect(opaque?.hint?.contains("http") == true)
        }
    }

    @Test func uploadsReachInputsInTheDocumentShadowRootsAndFrames() async throws {
        let directory = try temporaryDirectory("ab-upload")
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let first = directory + "/first.txt"
        let second = directory + "/second.csv"
        try Data("hello".utf8).write(to: URL(fileURLWithPath: first))
        try Data("a,b,c".utf8).write(to: URL(fileURLWithPath: second))

        try await withPage("/upload.html") { page, _ in
            let both = try await page.upload(target: .css("#docs"), files: [first, second])
            #expect(both.files == [first, second])
            #expect(try await page.eval(expression: "document.getElementById('docs-out').textContent").value
                == .string("first.txt:5,second.csv:5"))

            let tooMany = await #expect(throws: ABError.self) {
                try await page.upload(target: .css("#avatar"), files: [first, second])
            }
            #expect(tooMany?.code == .invalidArguments)
            let notAFileInput = await #expect(throws: ABError.self) {
                try await page.upload(target: .css("h1"), files: [first])
            }
            #expect(notAFileInput?.code == .actionFailed)
            let absent = await #expect(throws: ABError.self) {
                try await page.upload(target: .css("#nope"), files: [first], timeout: .milliseconds(300))
            }
            #expect(absent?.code == .targetNotFound)

            let snapshot = try await page.snapshot(mode: .interactive)
            let shadowRef = try #require(
                Self.ref(named: "Shadow file", in: snapshot.nodes), "\(SnapshotRenderer.text(snapshot))")
            _ = try await page.upload(target: .elementRef(shadowRef), files: [second])
            let shadowOut = try await page.eval(expression: "window.shadowOut()", world: .main)
            #expect(shadowOut.value == .string("second.csv:5"))

            let frameRef = try #require(
                Self.ref(named: "Framed file", in: snapshot.nodes), "\(SnapshotRenderer.text(snapshot))")
            _ = try await page.upload(target: .elementRef(frameRef), files: [first])
            let framed = try await page.eval(
                expression: "document.querySelector('iframe').contentDocument.getElementById('framed-out').textContent")
            #expect(framed.value == .string("first.txt"))
        }
    }

    @Test func downloadsLandInTheDirectoryAndCanBeMoved() async throws {
        let directory = try temporaryDirectory("ab-downloads")
        defer { try? FileManager.default.removeItem(atPath: directory) }
        try await withPage("/downloads.html", downloads: directory) { page, browserTabs in
            _ = try await page.click(target: .css("#report"))
            let saveAs = directory + "/kept/report-copy.txt"
            let record = try await browserTabs.waitForDownload(tab: page.tabID, timeout: .seconds(15), saveAs: saveAs)
            #expect(record.state == .completed)
            #expect(record.suggestedFilename == "report.txt")
            #expect(record.path == saveAs)
            #expect(record.tab == page.tabID)
            #expect(try String(contentsOfFile: saveAs, encoding: .utf8) == FixturePages.reportText)

            let listed = try await browserTabs.downloadList(tab: page.tabID)
            #expect(listed.map(\.id) == [record.id])
            #expect(try await browserTabs.downloadList(tab: try TabID(number: 9)).isEmpty)
            let none = await #expect(throws: ABError.self) {
                try await browserTabs.waitForDownload(tab: nil, timeout: .milliseconds(300), saveAs: nil)
            }
            #expect(none?.code == .timeout)
        }
    }

    @Test func pdfExportWritesAPDFFile() async throws {
        let directory = try temporaryDirectory("ab-pdf")
        defer { try? FileManager.default.removeItem(atPath: directory) }
        try await withPage("/state.html") { page, _ in
            let numbered = try await page.printPDF(options: PDFOptions(), outputPath: nil, defaultDirectory: directory)
            #expect(numbered.path == directory + "/page-t1-1.pdf")
            #expect(numbered.base64 == nil)
            let bytes = try Data(contentsOf: URL(fileURLWithPath: numbered.path))
            #expect(bytes.count == numbered.bytes)
            #expect(bytes.starts(with: Array("%PDF-".utf8)))

            let explicit = directory + "/nested/landscape.pdf"
            let inline = try await page.printPDF(
                options: PDFOptions(landscape: true, background: true, inline: true), outputPath: explicit,
                defaultDirectory: directory)
            #expect(inline.path == explicit)
            let decoded = try #require(inline.base64.flatMap { Data(base64Encoded: $0) })
            #expect(decoded.starts(with: Array("%PDF-".utf8)))
            #expect(FileManager.default.fileExists(atPath: explicit))
        }
    }

    // MARK: - Helpers

    private func withPage(
        _ path: String,
        _ body: @escaping @Sendable (BrowserPage, FixtureServer) async throws -> Void
    ) async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }
        try await TestBrowser.with { browser in
            let page = try await browser.activePage()
            _ = try await page.open(try PageURL(parsing: server.url(path)))
            try await body(page, server)
        }
    }

    private func withPage(
        _ path: String,
        downloads directory: String,
        _ body: @escaping @Sendable (BrowserPage, BrowserTabs) async throws -> Void
    ) async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group)
        defer { Task { await server.stop() } }
        try await TestBrowser.with { browser in
            try await browser.tabs.enableDownloads(into: directory)
            let page = try await browser.activePage()
            _ = try await page.open(try PageURL(parsing: server.url(path)))
            try await body(page, browser.tabs)
        }
    }

    private func temporaryDirectory(_ prefix: String) throws -> String {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(8))").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }

    private static func ref(named name: String, in nodes: [SnapshotNode]) -> Int? {
        for node in nodes {
            if node.isInteractive, node.name.contains(name), case .element(let number)? = node.ref {
                return number
            }
            if let found = ref(named: name, in: node.children) {
                return found
            }
        }
        return nil
    }
}
