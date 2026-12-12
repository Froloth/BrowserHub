import ABCore
import ABProtocol
import Foundation
import NIOCore
import NIOPosix
import Testing

/// Serves manifest JSON and zip bytes over loopback HTTP for `froloth-browser install` E2E tests.
private final class InstallFixtureServer: Sendable {
    typealias Routes = @Sendable (_ path: String, _ port: Int) -> (status: Int, body: [UInt8])

    let port: Int
    private let channel: any Channel

    private init(port: Int, channel: any Channel) {
        self.port = port
        self.channel = channel
    }

    static func start(routes: @escaping Routes) async throws -> Self {
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { child in
                child.eventLoop.makeCompletedFuture {
                    try child.pipeline.syncOperations.addHandler(InstallFixtureHandler(routes: routes))
                }
            }
        let listener = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
        return Self(port: listener.localAddress?.port ?? 0, channel: listener)
    }

    func url(_ path: String) -> String {
        "http://127.0.0.1:\(port)\(path)"
    }

    func stop() async {
        try? await channel.close()
    }
}

private final class InstallFixtureHandler: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    private let routes: InstallFixtureServer.Routes
    private var request = ""

    init(routes: @escaping InstallFixtureServer.Routes) {
        self.routes = routes
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer = unwrapInboundIn(data)
        request += buffer.readString(length: buffer.readableBytes) ?? ""
        guard request.contains("\r\n\r\n") else { return }
        let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let (status, body) = routes(path, context.channel.localAddress?.port ?? 0)
        let head = "HTTP/1.1 \(status) OK\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var out = context.channel.allocator.buffer(capacity: head.utf8.count + body.count)
        out.writeString(head)
        out.writeBytes(body)
        let activeChannel = context.channel
        context.writeAndFlush(wrapOutboundOut(out)).whenComplete { _ in activeChannel.close(promise: nil) }
    }
}

@Suite(.serialized)
struct InstallEndToEndTests {
    private static let version = "131.0.6778.85"

    @Test func installStatusConflictsValidationAndRemoveLifecycle() async throws {
        let platform = try #require(CFTPlatform.current)
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("ab-install-e2e-\(UUID().uuidString.prefix(8))")
        let cli = CLI()
        defer {
            cli.cleanUp()
            try? FileManager.default.removeItem(at: staging)
        }

        try Self.verifyBeforeInstallAndConflicts(cli)

        let archiveBytes = try Self.makeArchive(in: staging, platform: platform)
        let digest = SHA256.digestHex(archiveBytes)
        let server = try await InstallFixtureServer.start { path, port in
            switch path {
            case "/manifest.json": (200, Self.manifestBytes(port: port, platform: platform, digest: digest))
            case "/chrome.zip": (200, archiveBytes)
            default: (404, Array("not found".utf8))
            }
        }
        do {
            try await Self.verifyInstallAndRemove(cli: cli, manifestURL: server.url("/manifest.json"), digest: digest)
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }

    private static func verifyBeforeInstallAndConflicts(_ cli: CLI) throws {
        let initial = try cli.run("install", "--status", "--json")
        #expect(initial.status == 0)
        let initialData = try #require(try initial.envelope().data)
        #expect(initialData["installed"] == false)

        let bothFlags = try cli.run("install", "--status", "--remove", "--json")
        #expect(bothFlags.status == ExitCode.usage.rawValue)
        #expect(try bothFlags.envelope().error?.code == .invalidArguments)

        let versionAndChannel = try cli.run(
            "install", "--version", Self.version, "--channel", "Stable", "--json")
        #expect(versionAndChannel.status == ExitCode.usage.rawValue)
        #expect(try versionAndChannel.envelope().error?.code == .invalidArguments)
    }

    private static func verifyInstallAndRemove(cli: CLI, manifestURL: String, digest: String) async throws {
        let badSHA = String(repeating: "0", count: 64)
        let mismatch = try await cli.runAsync(["install", "--manifest-url", manifestURL, "--sha256", badSHA, "--json"])
        #expect(mismatch.status == ExitCode.browser.rawValue)
        #expect(!FileManager.default.fileExists(atPath: AppPaths.currentBrowserManifestPath(home: cli.home)))

        let installed = try await cli.runAsync(["install", "--manifest-url", manifestURL, "--sha256", digest, "--json"])
        #expect(installed.status == 0, "stderr: \(installed.stderr)")
        let installedData = try #require(try installed.envelope().data)
        #expect(installedData["verified"] == true)
        #expect(installedData["reused"] == false)
        #expect(installedData["record"]?["version"] == .string(Self.version))

        let manifestPath = AppPaths.currentBrowserManifestPath(home: cli.home)
        let perms = try FileManager.default.attributesOfItem(atPath: manifestPath)[.posixPermissions] as? Int
        #expect(perms == 0o600)

        let active = try cli.run("install", "--status", "--json")
        #expect(active.status == 0)
        let activeData = try #require(try active.envelope().data)
        #expect(activeData["installed"] == true)
        #expect(activeData["executable"] == true)

        let removed = try cli.run("install", "--remove", "--json")
        #expect(removed.status == 0)
        #expect(try #require(try removed.envelope().data)["removed"] == true)
        #expect(!FileManager.default.fileExists(atPath: manifestPath))
    }

    private static func manifestBytes(port: Int, platform: CFTPlatform, digest: String) -> [UInt8] {
        let downloadURL = "http://127.0.0.1:\(port)/chrome.zip"
        let json = """
        {"channels":{"Stable":{"version":"\(Self.version)","revision":"1",\
        "downloads":{"chrome":[{"platform":"\(platform.rawValue)","url":"\(downloadURL)","sha256":"\(digest)"}]}}}}
        """
        return Array(json.utf8)
    }

    private static func makeArchive(in staging: URL, platform: CFTPlatform) throws -> [UInt8] {
        let files = FileManager.default
        let binaryURL = staging.appendingPathComponent(platform.executableRelativePath)
        try files.createDirectory(at: binaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binaryURL)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-r", "archive.zip", platform.archiveRoot]
        zip.currentDirectoryURL = staging
        try zip.run()
        zip.waitUntilExit()
        #expect(zip.terminationStatus == 0)
        return [UInt8](try Data(contentsOf: staging.appendingPathComponent("archive.zip")))
    }
}
