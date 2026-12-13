import ABCore
import ABProtocol
import ABRemote
import Foundation
@testable import HubRemote
import Testing

@Suite struct RemoteInputTests {
    private let session = SessionID.default
    private let owner = ControlOwner.cli

    private func point(_ x: Double, _ y: Double) throws -> NormalizedPoint {
        try #require(NormalizedPoint(u: x, v: y))
    }

    private func plan(
        _ message: RemoteClientMessage, _ pointer: RemotePointerState
    ) throws(RemoteBridgeError) -> HumanInputParams? {
        try RemoteInputPlanner.humanInput(for: message, session: session, owner: owner, pointer: pointer)
    }

    @Test func pointsBecomeViewportPixels() throws {
        let pointer = RemotePointerState(viewport: ViewportSize(width: 800, height: 600))
        let tap = try #require(try RemoteInputPlanner.humanInput(
            for: .tap(try point(0.25, 0.5), count: 5), session: session, owner: owner, pointer: pointer))
        #expect(tap.action == .mouseClick && tap.x == 200 && tap.y == 300 && tap.clickCount == 2)
        let hover = try RemoteInputPlanner.humanInput(
            for: .pointerMove(try point(1, 1)), session: session, owner: owner, pointer: pointer)
        #expect(hover?.action == .mouseMove)
        var held = pointer
        held.buttonHeld = true
        let drag = try RemoteInputPlanner.humanInput(
            for: .pointerMove(try point(0, 0)), session: session, owner: owner, pointer: held)
        #expect(drag?.action == .mouseDragMove && drag?.x == 0)
        let scroll = try RemoteInputPlanner.humanInput(
            for: .scroll(try point(0.5, 0.5), deltaY: 120), session: session, owner: owner, pointer: pointer)
        #expect(scroll?.action == .mouseScroll && scroll?.deltaY == 120)
    }

    @Test func pageInputAndRefusals() throws {
        let none = RemotePointerState()
        #expect(throws: RemoteBridgeError.noFrame) {
            try plan(.pointerDown(try point(0, 0)), none)
        }
        #expect(throws: RemoteBridgeError.invalidURL) {
            try plan(.openURL("not a url"), none)
        }
        #expect(throws: RemoteBridgeError.invalidTab) {
            try plan(.switchTab("7"), none)
        }
        let back = try plan(.navigate(.back), none)
        #expect(back?.action == .back)
        let tab = try plan(.switchTab("t3"), none)
        #expect(tab?.action == .tabSwitch && tab?.tab?.rawValue == "t3")
        let text = try plan(.insertText("pw"), none)
        #expect(text?.text?.expose() == "pw" && text?.redactedSummary.contains("pw") == false)
        #expect(try plan(.listTabs, none) == nil)
    }

    @Test func movesWaitingAtTheEndAreCoalesced() throws {
        var buffer = RemoteInputBuffer()
        let messages: [RemoteClientMessage] = [
            .pointerDown(try point(0, 0)), .pointerMove(try point(0.1, 0)), .pointerMove(try point(0.2, 0)),
            .pointerMove(try point(0.3, 0)), .pointerUp(try point(0.3, 0)), .pointerMove(try point(0.4, 0))
        ]
        for (index, message) in messages.enumerated() {
            buffer.append(RemoteClientEnvelope(seq: UInt64(index), message: message))
        }
        #expect(buffer.pending.map(\.seq) == [0, 3, 4, 5])
        #expect(buffer.next()?.seq == 0)
        buffer.removeAll()
        #expect(buffer.next() == nil)
    }

    @Test func ownersStayInsideTheLeaseAlphabet() throws {
        let device = try #require(UUID(uuidString: "ABCDEF01-2345-6789-ABCD-EF0123456789"))
        let first = try RemoteSessionController.mintOwner(for: device)
        let second = try RemoteSessionController.mintOwner(for: device)
        #expect(first.ownerToken.hasPrefix("rm-abcdef01-") && first.ownerToken.count == 20)
        #expect(first != second)
        let id = RemoteHandoffCatalog.stableID(of: try SessionID("work"))
        #expect(id == RemoteHandoffCatalog.stableID(of: try SessionID("work")))
        #expect(id != RemoteHandoffCatalog.stableID(of: try SessionID("other")))
    }
}

@Suite struct RemoteHostTests {
    private func temporaryStore() -> RemoteHostStore {
        RemoteHostStore(directory: FileManager.default.temporaryDirectory.path + "/hubremote-\(UUID().uuidString)")
    }

    @Test func identityAndRegistryPersistOwnerOnly() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(atPath: store.directory) }
        let identity = try store.loadOrCreateIdentity()
        #expect(try store.loadOrCreateIdentity().signingPublicKey == identity.signingPublicKey)
        let phone = TestPhone()
        #expect(try store.updateRegistry { $0.revoke(id: phone.deviceID) } == false)
        try store.updateRegistry { $0.upsert(phone.device) }
        #expect(try store.updateRegistry { $0.revoke(id: phone.deviceID) })
        #expect(try store.loadRegistry().device(id: phone.deviceID)?.revoked == true)
        for path in [store.hostPath, store.devicesPath] {
            let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]
            #expect(mode as? Int == 0o600)
        }
    }

    @Test func symbolicLinksAreRefused() throws {
        let store = temporaryStore()
        defer { try? FileManager.default.removeItem(atPath: store.directory) }
        _ = try store.loadOrCreateIdentity()
        let target = store.directory + "/elsewhere.json"
        try Data("{}".utf8).write(to: URL(fileURLWithPath: target))
        try FileManager.default.createSymbolicLink(atPath: store.offerPath, withDestinationPath: target)
        #expect(throws: RemoteFileError.symlink(store.offerPath)) { try store.loadOffer() }
        #expect(throws: RemoteFileError.symlink(store.offerPath)) {
            try RemotePrivateFile.write(Data("x".utf8), to: store.offerPath)
        }
        #expect(try String(contentsOfFile: target, encoding: .utf8) == "{}")
    }

    @Test func tailscaleIsTheDefaultAddress() throws {
        let interfaces: [RemoteNetworkAddresses.Interface] = [
            .init(name: "lo0", address: 0x7F00_0001), .init(name: "en0", address: 0xC0A8_0105),
            .init(name: "en0", address: 0xA9FE_0001), .init(name: "utun4", address: 0x6440_0102),
            .init(name: "en5", address: 0x6440_0103)
        ]
        #expect(RemoteNetworkAddresses.tailscaleAddresses(in: interfaces) == ["100.64.1.2"])
        #expect(RemoteNetworkAddresses.lanAddresses(in: interfaces) == ["192.168.1.5"])
        #expect(!RemoteNetworkAddresses.isTailscale(0x6480_0001))
        let defaults = try RemoteCLIOptions.parse([])
        #expect(defaults.port == 49_588 && defaults.ttl == 300 && defaults.usesRemoteSudo)
        #expect(try defaults.addresses(interfaces: interfaces) == ("100.64.1.2", ["100.64.1.2"]))
        #expect(throws: RemoteUsageError.self) { try defaults.addresses(interfaces: [interfaces[1]]) }
        let everywhere = try RemoteCLIOptions.parse(["--host", "0.0.0.0", "--no-remotesudo"])
        #expect(try everywhere.addresses(interfaces: interfaces) == ("0.0.0.0", ["100.64.1.2", "192.168.1.5"]))
        #expect(!everywhere.usesRemoteSudo)
        #expect(throws: RemoteUsageError.self) {
            try RemoteCLIOptions.parse(["--require-remotesudo", "--no-remotesudo"])
        }
        #expect(throws: RemoteUsageError.self) { try RemoteCLIOptions.parse(["--ttl", "5"]) }
    }

    @Test func theQRCodeIsUprightAndFramesAreJPEG() throws {
        let modules = try #require(RemoteQRCode.modules(for: "browserhub://pair?v=1"))
        let size = modules.count
        #expect(size >= 21 && modules.allSatisfy { $0.count == size })
        // Finder patterns sit at the top left, top right and bottom left, never at the bottom right.
        let finder = { (row: Int, column: Int) in (0..<7).allSatisfy { modules[row][column + $0] } }
        #expect(finder(0, 0) && finder(0, size - 7) && finder(size - 1, 0))
        #expect(!finder(size - 1, size - 7))
        let text = RemoteQRCode.render(modules, colored: false)
        #expect(text.split(separator: "\n").count == (size + 4 + 1) / 2)

        let frame = try #require(RemoteFrameTranscoder.jpeg(fromPNG: TestImages.png))
        #expect(frame.jpeg.prefix(2) == Data([0xFF, 0xD8]) && frame.pixelWidth == 8 && frame.pixelHeight == 4)
        #expect(RemoteFrameTranscoder.jpeg(fromPNG: Data("not a png".utf8)) == nil)
    }
}
