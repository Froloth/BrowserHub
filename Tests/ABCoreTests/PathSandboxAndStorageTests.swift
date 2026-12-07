import ABCore
import Testing

@Suite struct PathSandboxTests {
    @Test func absolutePathsAreNormalized() throws {
        let sandbox = PathSandbox()
        #expect(try sandbox.validate("/tmp//a/./b.pdf", purpose: "output") == "/tmp/a/b.pdf")
        #expect(try sandbox.validate("/", purpose: "output") == "/")
    }

    @Test func malformedPathsAreUsageErrors() {
        for path in ["", "relative/file.pdf", "./file.pdf", "/tmp/a\u{0}b"] {
            let error = #expect(throws: ABError.self) { try PathSandbox().validate(path, purpose: "output") }
            #expect(error?.code == .invalidArguments, "\(path)")
        }
    }

    @Test func traversalIsBlockedByPolicy() {
        for path in ["/tmp/../etc/passwd", "/tmp/a/..", "/../x"] {
            let error = #expect(throws: ABError.self) { try PathSandbox().validate(path, purpose: "output") }
            #expect(error?.code == .policyBlocked, "\(path)")
            #expect(error?.code.exitCode == .policyBlocked)
        }
        // A name that only starts with dots is not a parent step.
        #expect(throws: Never.self) { try PathSandbox().validate("/tmp/..hidden/...", purpose: "output") }
    }

    @Test func aRootConfinesPaths() throws {
        let sandbox = PathSandbox(root: "/home/agent/artifacts/")
        #expect(sandbox.root == "/home/agent/artifacts")
        #expect(try sandbox.validate("/home/agent/artifacts/s/page.pdf", purpose: "output")
            == "/home/agent/artifacts/s/page.pdf")
        #expect(try sandbox.validate("/home/agent/artifacts", purpose: "output") == "/home/agent/artifacts")
        for outside in ["/home/agent/artifacts-other/x", "/home/agent/x", "/etc/passwd"] {
            let error = #expect(throws: ABError.self) { try sandbox.validate(outside, purpose: "output") }
            #expect(error?.code == .policyBlocked, "\(outside)")
        }
    }

    @Test func relativePathsJoinTheDirectory() {
        #expect(PathSandbox.absolute("a.txt", relativeTo: "/work") == "/work/a.txt")
        #expect(PathSandbox.absolute("a.txt", relativeTo: "/work/") == "/work/a.txt")
        #expect(PathSandbox.absolute("/abs/a.txt", relativeTo: "/work") == "/abs/a.txt")
    }

    @Test func downloadsLiveUnderTheSessionArtifacts() throws {
        let paths = try AppPaths.resolve(environment: ["FROLOTH_BROWSER_HOME": "/h"], userHome: "/u")
        #expect(paths.sessionDownloadsDirectory(try SessionID("work")) == "/h/artifacts/work/downloads")
    }
}

@Suite struct StorageModelTests {
    @Test func cookieValuesAreMaskedAndDomainsMatchSubdomains() throws {
        let cookie = CookieRecord(
            name: "sid", value: "secret", domain: ".example.test", path: "/", httpOnly: true, sameSite: .lax)
        #expect(cookie.masked().value == "[REDACTED]")
        #expect(cookie.masked().name == "sid")
        #expect(cookie.belongs(toDomain: "example.test"))
        #expect(cookie.belongs(toDomain: "EXAMPLE.test"))
        #expect(!cookie.belongs(toDomain: "other.test"))
        let host = CookieRecord(name: "a", value: "b", domain: "a.example.test", path: "/")
        #expect(host.belongs(toDomain: "example.test"))
        #expect(!host.belongs(toDomain: "b.example.test"))
        let encoded = try JSONValue(encoding: cookie)
        #expect(encoded["sameSite"] == .string("Lax"))
        #expect(encoded["expires"] == nil)
        #expect(try encoded.decode(CookieRecord.self) == cookie)
    }

    @Test func cookieNamesAndValuesAreChecked() throws {
        try CookieRecord.validate(name: "session_id", value: "abc=def")
        for name in ["", "a b", "a;b", "a=b", "a\u{1}"] {
            #expect(throws: ABError.self) { try CookieRecord.validate(name: name, value: "v") }
        }
        let error = #expect(throws: ABError.self) { try CookieRecord.validate(name: "n", value: "top;secret") }
        #expect(error?.code == .invalidArguments)
        #expect(error?.message.contains("top") == false)
    }

    @Test func sameSiteParsesAnyCase() throws {
        #expect(try SameSitePolicy(parsing: "strict") == .strict)
        #expect(try SameSitePolicy(parsing: "NONE") == .noRestriction)
        #expect(SameSitePolicy.noRestriction.rawValue == "None")
        #expect(throws: ABError.self) { try SameSitePolicy(parsing: "sometimes") }
        #expect(StorageScope.allCases.map(\.rawValue) == ["local", "session"])
    }

    @Test func suggestedFilenamesCannotEscapeTheDownloadsDirectory() throws {
        #expect(DownloadRecord.safeFilename("report.txt") == "report.txt")
        #expect(DownloadRecord.safeFilename("../../etc/passwd") == ".._.._etc_passwd")
        #expect(DownloadRecord.safeFilename("..") == "download")
        #expect(DownloadRecord.safeFilename("") == "download")
        let record = DownloadRecord(id: "g", url: "http://x.test/f", suggestedFilename: "f", tab: .first)
        let encoded = try JSONValue(encoding: record)
        #expect(encoded["state"] == .string("inProgress"))
        #expect(encoded["path"] == nil)
        #expect(try encoded.decode(DownloadRecord.self) == record)
        let pdf = PDFResult(tab: "t1", url: "about:blank", path: "/tmp/p.pdf", bytes: 10)
        #expect(try JSONValue(encoding: pdf)["base64"] == nil)
    }
}
