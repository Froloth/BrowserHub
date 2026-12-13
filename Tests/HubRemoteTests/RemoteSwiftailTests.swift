import ABRemote
import Darwin
import Foundation
@testable import HubRemote
import Testing

/// The Swiftail transport's options, its recorded endpoint and the offers built from it, and the bridge serving a
/// transport that no listener of its own accepted.
@Suite struct RemoteSwiftailTests {
    private static let fqdn = "browserhub-mac.taild65e84.ts.net"

    private static let interfaces: [RemoteNetworkAddresses.Interface] = [
        .init(name: "en0", address: 0xC0A8_0105), .init(name: "utun4", address: 0x6440_0102)
    ]

    private static func endpoint(
        fqdn: String? = Self.fqdn + ".", addresses: [String] = ["100.101.102.103", "fd7a:115c:a1e0::1"]
    ) -> RemoteSwiftailEndpoint {
        RemoteSwiftailEndpoint(
            fqdn: fqdn, addresses: addresses, hostname: "browserhub-mac", port: 50_000,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000))
    }

    private static func temporaryFolder() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("hubremote-swiftail-\(UUID().uuidString)").path
    }

    @Test func swiftailIsTheDefaultTransport() throws {
        let defaults = try RemoteCLIOptions.parse([])
        #expect(defaults.transport == .swiftail && defaults.hostname == "browserhub-mac" && defaults.authKey == nil)
        let named = try RemoteCLIOptions.parse(["--transport", "swiftail", "--hostname", "mac-2", "--auth-key", "k-1"])
        #expect(named.transport == .swiftail && named.hostname == "mac-2" && named.authKey == "k-1")
        #expect(try RemoteCLIOptions.parse(["--transport", "direct"]).transport == .direct)
        #expect(try RemoteCLIOptions.parse(["--host", "192.168.1.5"]).transport == .direct, "--host implies direct")
        #expect(try RemoteCLIOptions.parse(["--transport", "direct", "--host", "0.0.0.0"]).transport == .direct)
        let refused: [[String]] = [
            ["--transport", "tcp"], ["--transport", "swiftail", "--host", "0.0.0.0"], ["--hostname", "-mac"],
            ["--hostname", "my mac"], ["--hostname", "mac.local"], ["--hostname", String(repeating: "a", count: 64)],
            ["--auth-key", ""], ["--auth-key", "tskey with space"], ["--auth-key"]
        ]
        for words in refused {
            #expect(throws: RemoteUsageError.self, "\(words)") { try RemoteCLIOptions.parse(words) }
        }
    }

    @Test func theAuthKeyFallsBackToTheEnvironment() throws {
        let environment = ["SWIFTAIL_AUTH_KEY": "tskey-env"]
        #expect(try RemoteCLIOptions.parse([]).resolvedAuthKey(environment: environment) == "tskey-env")
        let flagged = try RemoteCLIOptions.parse(["--auth-key", "tskey-flag"])
        #expect(flagged.resolvedAuthKey(environment: environment) == "tskey-flag")
        #expect(try RemoteCLIOptions.parse([]).resolvedAuthKey(environment: ["SWIFTAIL_AUTH_KEY": ""]) == nil)
        #expect(try RemoteCLIOptions.parse([]).resolvedAuthKey(environment: [:]) == nil)
    }

    @Test func theEndpointIsStoredOwnerOnly() throws {
        let store = RemoteHostStore(directory: Self.temporaryFolder())
        defer { try? FileManager.default.removeItem(atPath: store.directory) }
        #expect(try store.loadSwiftailEndpoint() == nil)
        try store.saveSwiftailEndpoint(Self.endpoint())
        #expect(try store.loadSwiftailEndpoint() == Self.endpoint())
        #expect(store.swiftailEndpointPath.hasSuffix("/remote-swiftail.json"))
        let mode = try FileManager.default.attributesOfItem(atPath: store.swiftailEndpointPath)[.posixPermissions]
        #expect(mode as? Int == 0o600)
    }

    @Test func offersPreferTheSwiftailNameAndIPv4() throws {
        let endpoint = Self.endpoint()
        #expect(endpoint.offerHosts == [Self.fqdn, "100.101.102.103"], "no trailing dot and no IPv6 literal")
        #expect(Self.endpoint(fqdn: nil).offerHosts == ["100.101.102.103"])
        #expect(Self.endpoint(fqdn: "", addresses: []).offerHosts.isEmpty)

        let route = try RemoteCLIOptions.parse([]).pairingRoute(endpoint: endpoint, interfaces: Self.interfaces)
        #expect(route == RemotePairingRoute(hosts: [Self.fqdn, "100.101.102.103"], port: 50_000, bind: nil))
        let identity = RemoteHostIdentity.generate()
        let offer = try RemotePairingResponder(identity: identity).makeOffer(
            macName: "Test Mac", hosts: route.hosts, port: route.port, expiresAt: Date().addingTimeInterval(300))
        try offer.validate()
        #expect(try RemotePairingOffer(deepLinkURL: offer.deepLinkURL()).hosts == [Self.fqdn, "100.101.102.103"])
    }

    @Test func pairFallsBackToTheTailscaleInterface() throws {
        let fallback = RemotePairingRoute(hosts: ["100.64.1.2"], port: 49_588, bind: "100.64.1.2")
        let defaults = try RemoteCLIOptions.parse([])
        #expect(try defaults.pairingRoute(endpoint: nil, interfaces: Self.interfaces) == fallback)
        let empty = Self.endpoint(fqdn: nil, addresses: [])
        #expect(try defaults.pairingRoute(endpoint: empty, interfaces: Self.interfaces) == fallback)
        let direct = try RemoteCLIOptions.parse(["--transport", "direct"])
        #expect(try direct.pairingRoute(endpoint: Self.endpoint(), interfaces: Self.interfaces) == fallback)
        let lan = try RemoteCLIOptions.parse(["--host", "192.168.1.5"])
        #expect(try lan.pairingRoute(endpoint: Self.endpoint(), interfaces: Self.interfaces).hosts == ["192.168.1.5"])
        #expect(throws: RemoteUsageError.self) {
            try defaults.pairingRoute(endpoint: nil, interfaces: [Self.interfaces[0]])
        }
    }

    @Test func theStateFolderIsPrivateAndNeverASymlink() throws {
        let home = Self.temporaryFolder()
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }
        let state = home + "/swiftail"
        try RemoteSwiftailHost.prepareStateDirectory(state)
        #expect(try FileManager.default.attributesOfItem(atPath: state)[.posixPermissions] as? Int == 0o700)
        #expect(chmod(state, 0o755) == 0)
        try RemoteSwiftailHost.prepareStateDirectory(state)
        #expect(try FileManager.default.attributesOfItem(atPath: state)[.posixPermissions] as? Int == 0o700)

        let link = home + "/linked"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: state)
        #expect(throws: RemoteFileError.symlink(link)) { try RemoteSwiftailHost.prepareStateDirectory(link) }
        let file = home + "/file"
        #expect(FileManager.default.createFile(atPath: file, contents: Data()))
        #expect(throws: RemoteSwiftailError.notDirectory(file)) {
            try RemoteSwiftailHost.prepareStateDirectory(file)
        }

        let lock = home + "/" + RemoteSwiftailHost.lockFileName
        let held = try RemoteSwiftailHost.claim(lock)
        #expect(throws: RemoteSwiftailError.nodeInUse(lock)) { try RemoteSwiftailHost.claim(lock) }
        close(held)
        close(try RemoteSwiftailHost.claim(lock))
    }

    /// The path Swiftail takes: a connection the bridge did not accept itself, handed to `accept(transport:)`.
    @Test func theBridgePairsOverAnyTransport() async throws {
        let bridge = try await TestBridge.start()
        let offer = try bridge.makeOffer()
        var pair: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        for descriptor in pair { try RemoteSocket.enable(descriptor, SOL_SOCKET, SO_NOSIGPIPE) }
        bridge.server.accept(transport: RemoteSocketConnection(descriptor: pair[0]))
        let phone = TestPhone()
        let phoneStream = RemoteFrameStream(RemoteSocketConnection(descriptor: pair[1]))
        let result = try await phone.pair(offer, over: phoneStream)
        #expect(result.done.first == RemoteWireTag.pairDone.rawValue)
        #expect(try bridge.store.loadRegistry().device(id: phone.deviceID) != nil)
        #expect(try bridge.store.loadOffer() == nil)
        await bridge.stop()
    }
}
