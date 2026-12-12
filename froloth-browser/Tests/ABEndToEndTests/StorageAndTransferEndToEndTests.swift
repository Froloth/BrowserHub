import ABCore
import ABFixtureServer
import ABProtocol
import Foundation
import NIOPosix
import Testing

/// Cookies, Web Storage, uploads, downloads, and PDF export through the real CLI and daemon.
@Suite(.serialized)
struct StorageAndTransferEndToEndTests {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    private func withServer(_ body: (FixtureServer) async throws -> Void) async throws {
        let server = try await FixtureServer.start(group: Self.group)
        do {
            try await body(server)
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }

    /// Checks that run before the browser is asked anything, so the stand-in browser is enough.
    @Test(arguments: TestBrowser.available)
    func badPathsAndFlagCombinationsFailBeforeTheBrowser(browser: TestBrowser) throws {
        let cli = CLI(browser: browser)
        defer { cli.cleanUp() }
        #expect(try cli.run("session", "open").status == 0)

        let escaping = try cli.run("pdf", "--output", cli.home + "/../escape.pdf", "--json")
        #expect(escaping.status == ExitCode.policyBlocked.rawValue)
        #expect(try escaping.envelope().error?.code == .policyBlocked)
        let escapingSave = try cli.run("wait", "--download", "--save-as", "/tmp/../etc/x.txt", "--json")
        #expect(escapingSave.status == ExitCode.policyBlocked.rawValue)

        let usageCases: [[String]] = [
            ["wait", "--save-as", cli.home + "/x.txt"],
            ["wait", "--download", "--fn", "true"],
            ["wait", "--download", "css=#x"],
            ["upload", "css=#docs"],
            ["upload", "css=#docs", cli.home + "/missing.txt"],
            ["upload", "css=#docs", cli.home],
            ["cookie", "set", "bad name", "v"],
            ["cookie", "set", "n", "v", "--same-site", "sometimes"],
            ["cookie", "set", "n", "v", "--url", "ftp://example.test/"]
        ]
        for arguments in usageCases {
            let result = try cli.run(arguments + ["--json"])
            #expect(result.status == ExitCode.usage.rawValue, "\(arguments): \(result.stdout) \(result.stderr)")
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func cookieValuesStayRedactedUnlessAskedFor() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/state.html")).status == 0)

            let text = try cli.run("cookie", "list")
            #expect(text.status == 0, "stderr: \(text.stderr)")
            #expect(text.stdout.contains("server_token=[REDACTED] domain=127.0.0.1 path=/ httpOnly sameSite=Lax"))
            #expect(!text.stdout.contains("srv-secret-42"))
            let json = try cli.run("cookie", "list", "--json")
            #expect(!json.stdout.contains("srv-secret-42"))
            let masked = try #require(try json.envelope().data).decode(CookieListResult.self)
            #expect(!masked.valuesShown)
            #expect(masked.cookies.map(\.value) == [Redacted<String>.placeholder])

            let shown = try #require(try cli.run("cookie", "list", "--show-values", "--json").envelope().data)
                .decode(CookieListResult.self)
            #expect(shown.valuesShown)
            #expect(shown.cookies.first?.value == "srv-secret-42")

            #expect(try cli.run("cookie", "set", "theme", "dark", "--same-site", "strict").status == 0)
            #expect(try cli.run("eval", "document.cookie").stdout == "theme=dark\n")
            let filtered = try cli.run("cookie", "list", "--domain", "127.0.0.1", "--show-values")
            #expect(filtered.stdout.contains("theme=dark domain=127.0.0.1 path=/ sameSite=Strict session"))
            #expect(try cli.run("cookie", "list", "--domain", "example.test").stdout == "no cookies\n")

            #expect(try cli.run("cookie", "delete", "theme").status == 0)
            #expect(try cli.run("eval", "document.cookie").stdout == "\n")
            #expect(try cli.run("cookie", "clear").status == 0)
            #expect(try cli.run("cookie", "list").stdout == "no cookies\n")
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func localAndSessionStorageAreReadAndWritten() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/state.html")).status == 0)
            let origin = server.url("")

            #expect(try cli.run("storage", "set", "greeting", "hello world").stdout
                == "set greeting in localStorage of \(origin)\n")
            #expect(try cli.run("storage", "get", "greeting").stdout == "hello world\n")
            #expect(try cli.run("storage", "set", "tab", "one", "--session-storage").status == 0)
            #expect(try cli.run("storage", "list").stdout == "greeting=hello world\n")
            #expect(try cli.run("storage", "list", "--session-storage").stdout == "tab=one\n")
            #expect(try cli.run("eval", "sessionStorage.getItem('tab')").stdout == "one\n")

            let missing = try cli.run("storage", "get", "nope", "--json")
            #expect(missing.status == ExitCode.targetNotFound.rawValue)
            #expect(try cli.run("storage", "delete", "greeting").stdout
                == "removed 1 from localStorage of \(origin)\n")
            #expect(try cli.run("storage", "clear", "--session-storage").stdout
                == "removed 1 from sessionStorage of \(origin)\n")
            #expect(try cli.run("storage", "list").stdout == "no entries in localStorage of \(origin)\n")

            #expect(try cli.run("open", "about:blank").status == 0)
            let opaque = try cli.run("storage", "list", "--json")
            #expect(opaque.status == ExitCode.actionFailed.rawValue)
            #expect(try opaque.envelope().error?.message.contains("no storage origin") == true)
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func uploadsSetFilesOnARealFileInput() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            let inputs = cli.home + "/inputs"
            try FileManager.default.createDirectory(atPath: inputs, withIntermediateDirectories: true)
            try Data("hello".utf8).write(to: URL(fileURLWithPath: inputs + "/a.txt"))
            try Data("123456".utf8).write(to: URL(fileURLWithPath: inputs + "/b.bin"))
            #expect(try cli.run("open", server.url("/upload.html")).status == 0)

            let uploaded = try cli.run("upload", "css=#docs", inputs + "/a.txt", inputs + "/b.bin", "--json")
            #expect(uploaded.status == 0, "stderr: \(uploaded.stderr)")
            let result = try #require(try uploaded.envelope().data).decode(PageUploadResult.self)
            #expect(result.files == [inputs + "/a.txt", inputs + "/b.bin"])
            #expect(try cli.run("get", "text", "css=#docs-out").stdout == "a.txt:5,b.bin:6\n")

            let single = try cli.run("upload", "css=#avatar", inputs + "/a.txt", inputs + "/b.bin", "--json")
            #expect(single.status == ExitCode.usage.rawValue)
            let notInput = try cli.run("upload", "css=h1", inputs + "/a.txt", "--json")
            #expect(notInput.status == ExitCode.actionFailed.rawValue)
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func downloadsAreWaitedForMovedAndListed() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/downloads.html")).status == 0)
            #expect(try cli.run("click", "css=#report").status == 0)

            let saveAs = cli.home + "/saved/report.txt"
            let waited = try cli.run("wait", "--download", "--save-as", saveAs, "--timeout-ms", "15000", "--json")
            #expect(waited.status == 0, "stderr: \(waited.stderr)")
            let download = try #require(try waited.envelope().data).decode(DownloadWaitResult.self).download
            #expect(download.state == .completed)
            #expect(download.suggestedFilename == "report.txt")
            #expect(download.path == saveAs)
            #expect(try String(contentsOfFile: saveAs, encoding: .utf8) == FixturePages.reportText)

            let listed = try cli.run("download", "list")
            let size = FixturePages.reportText.utf8.count
            #expect(listed.stdout.hasPrefix("completed \(size)"))
            #expect(listed.stdout.contains("report.txt \(saveAs) tab=t1"))
            #expect(try cli.run("download", "list", "--tab", "t2").stdout == "no downloads\n")
            let none = try cli.run("wait", "--download", "--timeout-ms", "300", "--json")
            #expect(none.status == ExitCode.timeout.rawValue)
        }
    }

    @Test(.enabled(if: CLI.isBrowserAvailable, "no Chromium-family browser is installed"))
    func pdfExportWritesArtifactsAndInlineBytes() async throws {
        try await withServer { server in
            let cli = CLI(browser: .real)
            defer { cli.cleanUp() }
            #expect(try cli.run("open", server.url("/state.html")).status == 0)

            let first = try cli.run("pdf")
            #expect(first.status == 0, "stderr: \(first.stderr)")
            let defaultPath = cli.home + "/artifacts/default/page-t1-1.pdf"
            #expect(first.stdout.hasPrefix(defaultPath + " "))
            let bytes = try Data(contentsOf: URL(fileURLWithPath: defaultPath))
            #expect(bytes.starts(with: Array("%PDF-".utf8)))

            let output = cli.home + "/exports/landscape.pdf"
            let inline = try cli.run("pdf", "--output", output, "--landscape", "--background", "--inline", "--json")
            #expect(inline.status == 0, "stderr: \(inline.stderr)")
            let result = try #require(try inline.envelope().data).decode(PDFResult.self)
            #expect(result.path == output)
            let decoded = try #require(result.base64.flatMap { Data(base64Encoded: $0) })
            #expect(decoded.starts(with: Array("%PDF-".utf8)))
            #expect(decoded.count == result.bytes)
            #expect(try Data(contentsOf: URL(fileURLWithPath: output)) == decoded)

            let plain = try #require(try cli.run("pdf", "--json").envelope().data).decode(PDFResult.self)
            #expect(plain.base64 == nil)
            #expect(plain.path == cli.home + "/artifacts/default/page-t1-2.pdf")
        }
    }
}
