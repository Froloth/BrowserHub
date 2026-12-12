import ABChromium
import ABCore
import Foundation
import NIOCore
import NIOPosix
import Testing

/// Serves fixed byte bodies over HTTP/1.1. `FixtureServer` answers with text only, and a zip archive is binary.
private final class BytesServer: Sendable {
    typealias Routes = @Sendable (_ path: String, _ port: Int) -> (status: Int, body: [UInt8])

    let port: Int
    private let channel: any Channel

    private init(port: Int, channel: any Channel) {
        self.port = port
        self.channel = channel
    }

    static func start(routes: @escaping Routes) async throws -> BytesServer {
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { child in
                child.eventLoop.makeCompletedFuture {
                    try child.pipeline.syncOperations.addHandler(BytesHandler(routes: routes))
                }
            }
        let listener = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
        return BytesServer(port: listener.localAddress?.port ?? 0, channel: listener)
    }

    func stop() async {
        try? await channel.close()
    }
}

private final class BytesHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private let routes: BytesServer.Routes
    private var request = ""

    init(routes: @escaping BytesServer.Routes) {
        self.routes = routes
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer = unwrapInboundIn(data)
        request += buffer.readString(length: buffer.readableBytes) ?? ""
        guard request.contains("\r\n\r\n") else { return }
        let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let reply = routes(path, context.channel.localAddress?.port ?? 0)
        let length = "Content-Length: \(reply.body.count)"
        let head = "HTTP/1.1 \(reply.status) Fixture\r\n\(length)\r\nConnection: close\r\n\r\n"
        var out = context.channel.allocator.buffer(capacity: head.utf8.count + reply.body.count)
        out.writeString(head)
        out.writeBytes(reply.body)
        let channel = context.channel
        context.writeAndFlush(wrapOutboundOut(out)).whenComplete { _ in channel.close(promise: nil) }
    }
}

/// A temporary home, a real zip made by `/usr/bin/zip`, and a local server for the archive and its manifests.
private struct World {
    enum Layout {
        case valid
        /// The browser is in the archive without its execute bit.
        case nonExecutable
        case noBrowser
    }

    static let version = "130.0.6723.58"

    let home: String
    let paths: AppPaths
    let server: BytesServer
    let archive: [UInt8]

    var digest: String { SHA256.digestHex(archive) }
    var installer: BrowserInstaller { BrowserInstaller(paths: paths, environment: ["PATH": "/usr/bin:/bin"]) }

    func url(_ path: String) -> String { "http://127.0.0.1:\(server.port)\(path)" }

    var entries: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: paths.browsersDirectory)) ?? ["<missing>"]
    }

    static func with<Result>(
        _ layout: Layout = .valid, manifestDigest: String? = nil, _ body: (Self) async throws -> Result
    ) async throws -> Result {
        let name = "ab-install-\(UUID().uuidString.prefix(8))"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let zipBytes = try makeArchive(in: root.appendingPathComponent("zip"), layout: layout)
        let listener = try await BytesServer.start { path, port in
            switch path {
            case "/chrome.zip": (200, zipBytes)
            case "/manifest.json": (200, manifest(port: port, digest: manifestDigest))
            case "/versions.json": (200, manifest(port: port, channels: false))
            case "/other-platform.json": (200, manifest(port: port, platform: "mac-x64"))
            case "/insecure.json": (200, Array(manifest(url: "http://example.test/chrome.zip").utf8))
            default: (404, Array("not found".utf8))
            }
        }
        let homePath = root.appendingPathComponent("home").path
        let resolved = try AppPaths.resolve(
            environment: [AppPaths.homeEnvironmentKey: homePath], userHome: "/nonexistent")
        let world = Self(home: homePath, paths: resolved, server: listener, archive: zipBytes)
        do {
            let result = try await body(world)
            await listener.stop()
            try? FileManager.default.removeItem(at: root)
            return result
        } catch {
            await listener.stop()
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    private static func manifest(
        port: Int, digest: String? = nil, channels: Bool = true, platform: String = "linux64"
    ) -> [UInt8] {
        let url = "http://127.0.0.1:\(port)/chrome.zip"
        return Array(manifest(url: url, digest: digest, channels: channels, platform: platform).utf8)
    }

    private static func manifest(
        url: String, digest: String? = nil, channels: Bool = true, platform: String = "linux64"
    ) -> String {
        let sha = digest.map { ",\"sha256\":\"\($0)\"" } ?? ""
        let download = "\"downloads\":{\"chrome\":[{\"platform\":\"\(platform)\",\"url\":\"\(url)\"\(sha)}]}"
        let release = "{\"version\":\"\(version)\",\"revision\":\"1\",\(download)}"
        return channels ? "{\"channels\":{\"Stable\":\(release)}}" : "{\"versions\":[\(release)]}"
    }

    private static func makeArchive(in directory: URL, layout: Layout) throws -> [UInt8] {
        let files = FileManager.default
        let top = directory.appendingPathComponent("chrome-linux64")
        try files.createDirectory(at: top, withIntermediateDirectories: true)
        let name = layout == .noBrowser ? "README" : "chrome"
        let file = top.appendingPathComponent(name)
        try Data("#!/bin/sh\necho mock-chrome \"$@\"\n".utf8).write(to: file)
        try files.setAttributes([.posixPermissions: layout == .nonExecutable ? 0o644 : 0o755], ofItemAtPath: file.path)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-r", "archive.zip", "chrome-linux64"]
        zip.currentDirectoryURL = directory
        try zip.run()
        zip.waitUntilExit()
        #expect(zip.terminationStatus == 0)
        return [UInt8](try Data(contentsOf: directory.appendingPathComponent("archive.zip")))
    }
}

@Suite struct BrowserInstallerTests {
    private static func request(
        _ world: World, path: String = "/manifest.json", sha: String? = nil
    ) throws -> InstallRequest {
        try InstallRequest(manifestURL: world.url(path), expectedSHA256: sha, platform: .linux64)
    }

    private static func permissions(_ path: String) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
    }

    private static func output(ofRunning path: String) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    @Test func installsDownloadsAndActivatesTheBrowser() async throws {
        try await World.with { world in
            let outcome = try await world.installer.install(Self.request(world))
            let record = outcome.record
            #expect(record.version == World.version)
            #expect(record.platform == .linux64)
            #expect(record.sha256 == world.digest)
            let directory = world.paths.managedBrowserDirectory(version: World.version, platform: .linux64)
            #expect(record.executablePath == directory + "/chrome-linux64/chrome")
            #expect(!outcome.verified && !outcome.reused)
            #expect(FileManager.default.isExecutableFile(atPath: record.executablePath))
            #expect(try Self.output(ofRunning: record.executablePath) == "mock-chrome --version\n")
            #expect(try Self.permissions(world.paths.currentBrowserManifestPath) == 0o600)
            #expect(try Self.permissions(world.paths.browsersDirectory) == 0o700)
            #expect(world.entries.sorted() == ["current.json", "linux64-" + World.version])
            let status = try world.installer.status()
            #expect(status == InstallStatus(installed: true, record: record, executable: true))
        }
    }

    @Test func theLocatorPrefersTheManagedBrowserOnceInstalled() async throws {
        try await World.with { world in
            let record = try await world.installer.install(Self.request(world)).record
            let found = try BrowserLocator.locate(
                explicitPath: nil, environment: [:], platform: .current, home: world.home
            ) { FileManager.default.isExecutableFile(atPath: $0) }
            #expect(found == BrowserExecutable(path: record.executablePath, source: .managed))
        }
    }

    @Test func aMatchingDigestIsReportedAsVerified() async throws {
        try await World.with { world in
            let outcome = try await world.installer.install(Self.request(world, sha: world.digest.uppercased()))
            #expect(outcome.verified)
        }
        try await World.with(manifestDigest: SHA256.digestHex(Array("other".utf8))) { world in
            let error = await #expect(throws: ABError.self) { try await world.installer.install(Self.request(world)) }
            #expect(error?.code == .engineError)
            #expect(world.entries.isEmpty)
        }
    }

    @Test func aDigestMismatchFailsAndLeavesNothingBehind() async throws {
        try await World.with { world in
            let wrong = String(repeating: "0", count: 64)
            let error = await #expect(throws: ABError.self) {
                try await world.installer.install(Self.request(world, sha: wrong))
            }
            #expect(error?.code == .engineError)
            #expect(error?.message.contains("SHA-256") == true)
            #expect(error?.details?["expected"] == .string(wrong))
            #expect(error?.details?["actual"] == .string(world.digest))
            #expect(world.entries.isEmpty)
            let status = try world.installer.status()
            #expect(status == InstallStatus(installed: false, record: nil, executable: false))
        }
    }

    @Test func aFailedReinstallKeepsTheWorkingInstall() async throws {
        try await World.with { world in
            let record = try await world.installer.install(Self.request(world)).record
            await #expect(throws: ABError.self) {
                try await world.installer.install(Self.request(world, sha: String(repeating: "0", count: 64)))
            }
            let status = try world.installer.status()
            #expect(status == InstallStatus(installed: true, record: record, executable: true))
        }
    }

    @Test func installingTheSameVersionAgainReusesIt() async throws {
        try await World.with { world in
            let first = try await world.installer.install(Self.request(world)).record
            let second = try await world.installer.install(Self.request(world))
            #expect(second.reused && second.record == first)
        }
    }

    @Test func anExactVersionIsFoundInAVersionsManifestAndTheEnvironmentSuppliesTheURL() async throws {
        try await World.with { world in
            let environment = [BrowserInstaller.manifestEnvironmentKey: world.url("/versions.json")]
            let installer = BrowserInstaller(paths: world.paths, environment: environment)
            let request = try InstallRequest(version: World.version, platform: .linux64)
            let outcome = try await installer.install(request)
            #expect(outcome.record.version == World.version)
        }
    }

    @Test func aBrowserWithoutTheExecuteBitIsMadeExecutable() async throws {
        try await World.with(.nonExecutable) { world in
            let record = try await world.installer.install(Self.request(world)).record
            #expect(FileManager.default.isExecutableFile(atPath: record.executablePath))
        }
    }

    @Test func badInputsFailWithoutInstalling() async throws {
        try await World.with(.noBrowser) { world in
            let missing = await #expect(throws: ABError.self) { try await world.installer.install(Self.request(world)) }
            #expect(missing?.message.contains("chrome-linux64/chrome") == true)
            let platform = try InstallRequest(manifestURL: world.url("/other-platform.json"), platform: .linux64)
            let noBuild = await #expect(throws: ABError.self) { try await world.installer.install(platform) }
            #expect(noBuild?.message.contains("linux64") == true)
            let insecure = await #expect(throws: ABError.self) {
                try await world.installer.install(Self.request(world, path: "/insecure.json"))
            }
            #expect(insecure?.code == .invalidArguments)
            let notFound = await #expect(throws: ABError.self) {
                try await world.installer.install(Self.request(world, path: "/missing.json"))
            }
            #expect(notFound?.code == .engineError && notFound?.retryable == true)
            #expect(world.entries.isEmpty)
        }
    }

    @Test func removeDeletesEverythingAndIsIdempotent() async throws {
        try await World.with { world in
            let nothing = try world.installer.remove()
            #expect(nothing == RemoveOutcome(removed: false, version: nil))
            _ = try await world.installer.install(Self.request(world))
            let removed = try world.installer.remove()
            #expect(removed == RemoveOutcome(removed: true, version: World.version))
            #expect(!FileManager.default.fileExists(atPath: world.paths.browsersDirectory))
            let status = try world.installer.status()
            #expect(!status.installed)
            let again = try world.installer.remove()
            #expect(!again.removed)
        }
    }

    @Test func aCorruptRecordIsReportedByStatus() async throws {
        try await World.with { world in
            try FileManager.default.createDirectory(
                atPath: world.paths.browsersDirectory, withIntermediateDirectories: true)
            try Data("{broken".utf8).write(to: URL(fileURLWithPath: world.paths.currentBrowserManifestPath))
            #expect(throws: ABError.self) { try world.installer.status() }
        }
    }
}
