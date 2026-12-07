import Foundation
import Testing

@testable import ABCore

@Suite struct SHA256Tests {
    @Test(arguments: [
        ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
        (
            "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        ),
        (
            "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqr"
                + "lmnopqrsmnopqrstnopqrstu",
            "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1"
        )
    ] as [(String, String)])
    func matchesTheNISTVectors(message: String, digest: String) {
        #expect(SHA256.digestHex(Array(message.utf8)) == digest)
        #expect(SHA256.digestHex(Data(message.utf8)) == digest)
    }

    @Test func oneMillionAs() {
        let message = [UInt8](repeating: 0x61, count: 1_000_000)
        #expect(SHA256.digestHex(message) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    @Test func chunkBoundariesDoNotChangeTheDigest() {
        let message = (0..<1_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }
        let whole = SHA256.digestHex(message)
        for chunk in [1, 3, 55, 56, 63, 64, 65, 127, 999] {
            var hasher = SHA256()
            for start in stride(from: 0, to: message.count, by: chunk) {
                hasher.update(Array(message[start..<min(start + chunk, message.count)]))
            }
            #expect(hasher.hexDigest() == whole, "chunk size \(chunk)")
        }
    }

    @Test func readingTheDigestDoesNotConsumeTheHasher() {
        var hasher = SHA256()
        hasher.update(Array("ab".utf8))
        _ = hasher.hexDigest()
        hasher.update(Array("c".utf8))
        #expect(hasher.hexDigest() == SHA256.digestHex(Array("abc".utf8)))
    }
}

@Suite struct InstallModelsTests {
    private static let stable = """
        {"timestamp":"2026-12-01T00:00:00.000Z","channels":{
          "Stable":{"channel":"Stable","version":"131.0.6778.85","revision":"1368529","downloads":{
            "chrome":[
              {"platform":"linux64","url":"https://example.test/131/linux64/chrome-linux64.zip"},
              {"platform":"mac-arm64","url":"https://example.test/131/mac-arm64/chrome-mac-arm64.zip"}],
            "chromedriver":[{"platform":"linux64","url":"https://example.test/131/chromedriver.zip"}]}},
          "Beta":{"channel":"Beta","version":"132.0.6834.6","revision":"1","downloads":{"chromedriver":[]}}}}
        """

    private static let known = """
        {"timestamp":"2026-12-01T00:00:00.000Z","versions":[
          {"version":"113.0.5672.0","revision":"1121455","downloads":{"chrome":[
            {"platform":"linux64","url":"https://example.test/113/chrome-linux64.zip","sha256":"\(String(repeating: "ab", count: 32))"}]}},
          {"version":"114.0.5735.0","revision":"1","downloads":{}}]}
        """

    @Test func channelManifestPicksTheChromeDownloadOfThePlatform() throws {
        let manifest = try CFTManifest.decode(Array(Self.stable.utf8))
        let release = try #require(manifest.release(channel: "stable"))
        #expect(release.version == "131.0.6778.85")
        #expect(release.chromeDownload(for: .linux64)?.url == "https://example.test/131/linux64/chrome-linux64.zip")
        #expect(release.chromeDownload(for: .macArm64)?.url.hasSuffix("chrome-mac-arm64.zip") == true)
        #expect(release.chromeDownload(for: .macX64) == nil)
        let beta = try #require(manifest.release(channel: "Beta"))
        #expect(beta.downloads.isEmpty)
        #expect(manifest.release(channel: "Canary") == nil)
    }

    @Test func versionManifestFindsAnExactVersionAndItsOptionalDigest() throws {
        let manifest = try CFTManifest.decode(Array(Self.known.utf8))
        let release = try #require(manifest.release(version: "113.0.5672.0"))
        #expect(release.channel == nil)
        #expect(release.chromeDownload(for: .linux64)?.sha256 == String(repeating: "ab", count: 32))
        #expect(manifest.release(version: "114.0.5735.0")?.downloads.isEmpty == true)
        #expect(manifest.release(version: "1.2.3.4") == nil)
    }

    @Test func documentsThatAreNotManifestsAreRejected() {
        for text in ["not json", "{}", "[]", "{\"versions\":\"x\"}"] {
            let error = #expect(throws: ABError.self) { try CFTManifest.decode(Array(text.utf8)) }
            #expect(error?.code == .engineError, "\(text)")
        }
    }

    @Test func platformsMapToTheArchiveLayout() {
        #expect(CFTPlatform.allCases.map(\.rawValue) == ["mac-arm64", "mac-x64", "linux64"])
        #expect(CFTPlatform.linux64.executableRelativePath == "chrome-linux64/chrome")
        #expect(
            CFTPlatform.macArm64.executableRelativePath
                == "chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing")
        #if os(Linux) && arch(x86_64)
        #expect(CFTPlatform.current == .linux64)
        #elseif os(macOS)
        #expect(CFTPlatform.current == (CFTPlatform.macArm64 as CFTPlatform?) || CFTPlatform.current == .macX64)
        #endif
    }

    @Test func managedPathsLiveUnderTheHome() throws {
        let paths = try AppPaths.resolve(environment: ["FROLOTH_BROWSER_HOME": "/h/ab"], userHome: "/u")
        #expect(paths.browsersDirectory == "/h/ab/browsers")
        #expect(paths.currentBrowserManifestPath == "/h/ab/browsers/current.json")
        #expect(AppPaths.currentBrowserManifestPath(home: "/h/ab") == paths.currentBrowserManifestPath)
        #expect(paths.managedBrowserDirectory(version: "131.0.6778.85", platform: .linux64)
            == "/h/ab/browsers/linux64-131.0.6778.85")
    }

    @Test func theRecordRoundTripsAndACorruptOneIsAnError() throws {
        let record = InstalledBrowserRecord(
            version: "131.0.6778.85", platform: .macArm64, executablePath: "/b/chrome",
            sha256: String(repeating: "0", count: 64), installedAtEpochSeconds: 1_790_000_000)
        #expect(try InstalledBrowserRecord.decode(record.encoded()) == record)
        #expect(throws: ABError.self) { try InstalledBrowserRecord.decode(Array("{\"version\":1}".utf8)) }
    }

    @Test func versionsThatCouldEscapeAPathAreRejected() throws {
        #expect(try InstallValidation.version("131.0.6778.85") == "131.0.6778.85")
        let long = String(repeating: "1.", count: 20)
        for bad in ["", "131", "1.2.3.4.5", "../1.2.3", "1..2", "1.2.3.x", "1.2.3.4/", long] {
            #expect(throws: ABError.self) { try InstallValidation.version(bad) }
        }
    }

    @Test func urlsMustBeHTTPSOrLoopbackHTTP() throws {
        for good in ["https://example.test/a.zip", "http://127.0.0.1:8080/a.zip", "http://localhost/a.zip"] {
            #expect(try InstallValidation.url(good, what: "u") == good)
        }
        let bad = [
            "http://example.test/a.zip", "file:///etc/passwd", "ftp://example.test/a", "-o/etc/x", "https://a b/",
            "http://127.0.0.1.evil.test/a", "http://127.0.0.1@evil.test/a", "https://example.test/\u{1}"
        ]
        for url in bad {
            #expect(throws: ABError.self) { try InstallValidation.url(url, what: "u") }
        }
    }

    @Test func requestsValidateEveryInput() throws {
        let request = try InstallRequest(channel: "beta", expectedSHA256: String(repeating: "AB", count: 32))
        #expect(request.channel == "Beta")
        #expect(request.expectedSHA256 == String(repeating: "ab", count: 32))
        #expect(try InstallRequest().channel == nil)
        #expect(throws: ABError.self) { try InstallRequest(version: "1.2.3.4", channel: "Stable") }
        #expect(throws: ABError.self) { try InstallRequest(channel: "nightly") }
        #expect(throws: ABError.self) { try InstallRequest(expectedSHA256: "abc") }
        #expect(throws: ABError.self) { try InstallRequest(manifestURL: "ftp://example.test/m.json") }
    }
}
