import ABRemote
import Foundation
@testable import HubRemote
import Synchronization

/// A bridge on `127.0.0.1` with a free port, its own store in a temporary folder, a mock daemon and an optional
/// mock RemoteSudo.
struct TestBridge {
    let directory: URL
    let store: RemoteHostStore
    let identity: RemoteHostIdentity
    let daemon: MockDaemon
    let gate: MockGate?
    let server: RemoteBridgeServer
    let port: UInt16
    let logLines: LogLines

    static func start(
        daemon: MockDaemon = MockDaemon(),
        gate: MockGate? = MockGate(approves: true),
        settings: RemoteSessionSettings = RemoteSessionSettings(),
        confirmPairing: (@Sendable (String, PairedMobileDevice) async -> Bool)? = nil
    ) async throws -> Self {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("hubremote-\(UUID().uuidString)", isDirectory: true)
        let hostStore = RemoteHostStore(directory: folder.path)
        let keys = try hostStore.loadOrCreateIdentity()
        let lines = LogLines()
        let context = RemoteBridgeContext(
            macName: "Test Mac", daemon: daemon, gate: gate, settings: settings, log: lines.append)
        let bridge = RemoteBridgeServer(
            configuration: RemoteBridgeConfiguration(
                host: "127.0.0.1", port: 0, store: hostStore, identity: keys, context: context,
                confirmPairing: confirmPairing))
        let bound = try await bridge.start()
        return Self(
            directory: folder, store: hostStore, identity: keys, daemon: daemon, gate: gate, server: bridge,
            port: bound, logLines: lines)
    }

    /// A fresh offer for this bridge, saved as `pair` saves it.
    func makeOffer(expiresIn seconds: TimeInterval = 300) throws -> RemotePairingOffer {
        let offer = RemotePairingOffer(
            offerID: UUID(), macName: "Test Mac", macSigningKey: identity.signingPublicKey,
            macKeyAgreementKey: identity.keyAgreementPublicKey,
            pairingSecret: RemoteCrypto.randomBytes(count: RemoteCrypto.pairingSecretLength),
            hosts: ["127.0.0.1"], port: port, expiresAt: Date().addingTimeInterval(seconds))
        try store.saveOffer(offer)
        return offer
    }

    /// Stores the phone as paired, without the pairing exchange.
    func register(_ phone: TestPhone) throws {
        try store.updateRegistry { $0.upsert(phone.device) }
    }

    /// A phone that is paired and authenticated, after `welcome` and `handoffs`.
    func connectedPhone() async throws -> (phone: TestPhone, session: PhoneSession) {
        let phone = TestPhone()
        try register(phone)
        let session = try await phone.authenticate(port: port, macSigningKey: identity.signingPublicKey)
        return (phone, session)
    }

    func stop() async {
        await server.stop()
        try? FileManager.default.removeItem(at: directory)
    }
}

/// What the bridge logged, for checks that secrets stay out of it.
final class LogLines: Sendable {
    private let lines = Mutex<[String]>([])

    var all: [String] { lines.withLock { $0 } }

    var append: @Sendable (String) -> Void {
        { line in self.lines.withLock { $0.append(line) } }
    }
}
