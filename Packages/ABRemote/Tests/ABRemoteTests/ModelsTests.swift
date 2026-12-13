import ABRemote
import Foundation
import Testing

@Suite("Device registry")
struct DeviceRegistryTests {
    private func makeDevice(name: String = "Test iPhone", key: UInt8 = 1) -> PairedMobileDevice {
        PairedMobileDevice(
            id: UUID(),
            name: name,
            signingKey: Data(repeating: key, count: 65),
            keyAgreementKey: Data(repeating: key &+ 1, count: 65),
            pairedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    @Test func upsertAddsThenReplacesById() {
        var registry = RemoteDeviceRegistry()
        var device = makeDevice()
        let other = makeDevice(name: "Other", key: 9)
        registry.upsert(device)
        registry.upsert(other)
        device.name = "Renamed"
        registry.upsert(device)

        #expect(registry.version == 1)
        #expect(registry.devices.map(\.name) == ["Renamed", "Other"])
        #expect(registry.device(id: other.id) == other)
        #expect(registry.device(signingKey: device.signingKey)?.id == device.id)
        #expect(registry.device(id: UUID()) == nil)
        #expect(registry.device(signingKey: Data()) == nil)
    }

    @Test func upsertSanitizesAndCapsTheName() {
        var registry = RemoteDeviceRegistry()
        let hostile = "\u{001B}[31mEvil\u{0000}\tPhone\u{202E}\r\n" + String(repeating: "가", count: 100)
        registry.upsert(makeDevice(name: hostile))

        let stored = registry.devices[0].name
        #expect(stored == "[31mEvilPhone" + String(repeating: "가", count: 51))
        #expect(stored.count == RemoteDeviceName.maxLength)
        #expect(RemoteDeviceName.sanitized(" \n\t ").isEmpty)
    }

    @Test func revokeAndMarkSeenReportUnknownDevices() {
        var registry = RemoteDeviceRegistry()
        let device = makeDevice()
        registry.upsert(device)
        let seen = Date(timeIntervalSince1970: 1_700_000_500)

        let known = [registry.markSeen(id: device.id, at: seen), registry.revoke(id: device.id)]
        let unknown = [registry.markSeen(id: UUID(), at: seen), registry.revoke(id: UUID())]
        #expect(known == [true, true])
        #expect(unknown == [false, false])
        #expect(registry.device(id: device.id)?.revoked == true)
        #expect(registry.device(id: device.id)?.lastSeenAt == seen)
        #expect(registry.devices.count == 1)
    }

    @Test func roundTripsThroughJSON() throws {
        var registry = RemoteDeviceRegistry()
        registry.upsert(makeDevice())
        registry.upsert(makeDevice(name: "Second", key: 5))
        registry.revoke(id: registry.devices[1].id)

        let data = try RemoteWireCoder.encode(registry)
        #expect(try RemoteWireCoder.decode(RemoteDeviceRegistry.self, from: data) == registry)
    }
}

@Suite("Normalized points")
struct NormalizedPointTests {
    @Test func clampsToTheUnitSquare() throws {
        let point = try #require(NormalizedPoint(u: -0.25, v: 1.5))
        #expect(point.u == 0 && point.v == 1)
        let inside = try #require(NormalizedPoint(u: 0.25, v: 0.75))
        #expect(inside.u == 0.25 && inside.v == 0.75)
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func rejectsValuesThatAreNotFinite(_ value: Double) {
        #expect(NormalizedPoint(u: value, v: 0.5) == nil)
        #expect(NormalizedPoint(u: 0.5, v: value) == nil)
    }

    @Test func mapsIntoTheViewport() throws {
        let point = try #require(NormalizedPoint(u: 0.5, v: 0.25))
        let mapped = try #require(point.viewportPoint(in: ViewportSize(width: 1280, height: 800)))
        #expect(mapped.x == 640 && mapped.y == 200)
    }

    @Test(arguments: [
        ViewportSize(width: 0, height: 800),
        ViewportSize(width: 1280, height: -1),
        ViewportSize(width: .nan, height: 800),
        ViewportSize(width: 1280, height: .infinity)
    ])
    func refusesAViewportWithoutArea(_ viewport: ViewportSize) throws {
        let point = try #require(NormalizedPoint(u: 0.5, v: 0.5))
        #expect(point.viewportPoint(in: viewport) == nil)
    }

    @Test func decodingClampsAndRejectsMissingValues() throws {
        let decoded = try RemoteWireCoder.decode(NormalizedPoint.self, from: Data(#"{"u":3,"v":-2}"#.utf8))
        #expect(decoded == NormalizedPoint(u: 1, v: 0))
        #expect(throws: DecodingError.self) {
            try RemoteWireCoder.decode(NormalizedPoint.self, from: Data(#"{"u":0.5}"#.utf8))
        }
    }
}

@Suite("Wire messages")
struct WireMessageTests {
    private func clientMessages(at point: NormalizedPoint) -> [RemoteClientMessage] {
        [
            .hello(deviceID: UUID(), appVersion: "1.0 (3)"),
            .listHandoffs,
            .takeControl(session: "shop"),
            .handBack(session: "shop"),
            .pointerDown(point),
            .pointerMove(point),
            .pointerUp(point),
            .tap(point, count: 2),
            .scroll(point, deltaY: -120.5),
            .insertText("한글 text \u{1F600}"),
            .key("Enter"),
            .navigate(.reload),
            .openURL("https://example.com/a?b=c"),
            .listTabs,
            .switchTab("tab-2"),
            .frameAck(sequence: 41),
            .heartbeat
        ]
    }

    private let serverMessages: [RemoteServerMessage] = [
        .welcome(macName: "Studio Mac", requiresRemoteSudo: true),
        .handoffs([
            HandoffSummary(
                id: UUID(), session: "shop", backend: .webkit, title: "Checkout", state: "waiting",
                reason: "captcha", gateKind: "human-check", tabCount: 2),
            HandoffSummary(id: UUID(), session: "mail", backend: .chromium, title: "", state: "idle", tabCount: 0)
        ]),
        .approvalPending(session: "shop", summary: "Take control", expiresAt: Date(timeIntervalSince1970: 1.75e9)),
        .controlState(session: "shop", phase: "active", detail: nil),
        .frame(
            sequence: 9, jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]), pixelWidth: 2560, pixelHeight: 1600,
            viewport: ViewportSize(width: 1280, height: 800)),
        .tabs([TabSummary(id: "tab-1", title: "Cart", url: "https://example.com", active: true)], active: "tab-1"),
        .pageState(
            session: "shop",
            url: "https://s.taobao.com/search?q=running",
            title: "Search",
            gateKind: "captcha",
            gateMarker: "frame:alibaba-punish",
            tabCount: 2
        ),
        .inputResult(seq: 12, summary: "clicked"),
        .error(seq: nil, code: "not_in_control", message: "Take control first."),
        .heartbeat
    ]

    @Test func everyClientMessageRoundTrips() throws {
        let messages = clientMessages(at: try #require(NormalizedPoint(u: 0.5, v: 0.25)))
        #expect(messages.count == 17)
        for (index, message) in messages.enumerated() {
            let envelope = RemoteClientEnvelope(seq: UInt64(UInt32.max) + UInt64(index), message: message)
            let data = try RemoteWireCoder.encode(envelope)
            #expect(try RemoteWireCoder.decode(RemoteClientEnvelope.self, from: data) == envelope)
        }
    }

    @Test func everyServerMessageRoundTrips() throws {
        #expect(serverMessages.count == 10)
        for message in serverMessages {
            let data = try RemoteWireCoder.encode(message)
            #expect(try RemoteWireCoder.decode(RemoteServerMessage.self, from: data) == message)
        }
    }

    @Test func theJSONFormIsStable() throws {
        let point = try #require(NormalizedPoint(u: 0.5, v: 0.25))
        let tap = RemoteClientEnvelope(seq: 3, message: .tap(point, count: 2))
        #expect(try json(tap) == #"{"message":{"tap":{"_0":{"u":0.5,"v":0.25},"count":2}},"seq":3}"#)
        #expect(try json(RemoteServerMessage.heartbeat) == #"{"heartbeat":{}}"#)
        let frame = RemoteServerMessage.frame(
            sequence: 1, jpeg: Data([1, 2, 3]), pixelWidth: 4, pixelHeight: 2,
            viewport: ViewportSize(width: 2, height: 1))
        let expected = #"{"frame":{"jpeg":"AQID","pixelHeight":2,"pixelWidth":4,"sequence":1,"#
            + #""viewport":{"height":1,"width":2}}}"#
        #expect(try json(frame) == expected)
    }

    private func json(_ message: some Encodable) throws -> String? {
        String(bytes: try RemoteWireCoder.encode(message), encoding: .utf8)
    }

    @Test func rejectsAnUnknownMessageAndAnUnknownNavigation() {
        #expect(throws: DecodingError.self) {
            try RemoteWireCoder.decode(RemoteClientMessage.self, from: Data(#"{"eraseDisk":{}}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try RemoteWireCoder.decode(RemoteClientMessage.self, from: Data(#"{"navigate":{"_0":"close"}}"#.utf8))
        }
    }
}

@Suite("RemoteSudo approval digest")
struct ApprovalDigestTests {
    private static let deviceID = UUID(uuidString: "0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0") ?? UUID()

    private let base = RemoteSudoApprovalDigest(
        session: "shop",
        purpose: "handoff.take-control",
        deviceID: deviceID,
        deviceSigningKeySHA256: String(repeating: "ab", count: 32),
        nonce: Data(0..<16),
        expiresAtUnix: 1_800_000_000
    )

    @Test func isDeterministicLowercaseHex() {
        let digest = base.hexDigest
        #expect(digest == base.hexDigest)
        #expect(digest.count == 64)
        #expect(digest.allSatisfy { "0123456789abcdef".contains($0) })
    }

    @Test func matchesTheDocumentedEncoding() {
        // The digest was computed outside Swift (Python hashlib) over the seven length-prefixed values.
        #expect(base.canonicalData.count == 7 * 8 + 13 + 4 + 20 + 16 + 64 + 16 + 8)
        #expect(base.canonicalData.prefix(21) == Data([0, 0, 0, 0, 0, 0, 0, 13]) + Data("bh-handoff-v1".utf8))
        #expect(base.hexDigest == "582186628f95fc12ee0473bde14ea1c14c4ec5795d693c602a092e4125035b4d")
    }

    @Test func changesWithEveryBoundField() {
        var variants: [RemoteSudoApprovalDigest] = Array(repeating: base, count: 6)
        variants[0].session = "shop2"
        variants[1].purpose = "handoff.hand-back"
        variants[2].deviceID = UUID()
        variants[3].deviceSigningKeySHA256 = String(repeating: "ac", count: 32)
        variants[4].nonce[15] ^= 0x01
        variants[5].expiresAtUnix += 1

        let digests = Set(variants.map(\.hexDigest) + [base.hexDigest])
        #expect(digests.count == 7)
    }

    @Test func fieldBoundariesCannotBeShifted() {
        var left = base
        left.session = "shop|handoff"
        left.purpose = "take"
        var right = base
        right.session = "shop"
        right.purpose = "|handofftake"
        #expect(left.hexDigest != right.hexDigest)

        var joined = base
        joined.session = "shophandoff.take-control"
        joined.purpose = ""
        #expect(joined.hexDigest != base.hexDigest)
    }

    @Test func bindsThePairedDeviceKeyAndWholeSeconds() {
        let device = PairedMobileDevice(
            id: Self.deviceID,
            name: "Test iPhone",
            signingKey: Data(repeating: 4, count: 65),
            keyAgreementKey: Data(repeating: 5, count: 65),
            pairedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let request = RemoteSudoApprovalDigest(
            session: "shop", purpose: "handoff.take-control", device: device, nonce: Data(0..<16),
            expiresAt: Date(timeIntervalSince1970: 1_800_000_000.9))

        #expect(request.deviceID == device.id)
        #expect(request.expiresAtUnix == 1_800_000_000)
        #expect(request.deviceSigningKeySHA256 == RemoteCrypto.sha256Hex(device.signingKey))
        #expect(request.deviceSigningKeySHA256.count == 64)
        #expect(RemoteCrypto.sha256Hex(Data("abc".utf8))
            == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

        var otherKey = device
        otherKey.signingKey = Data(repeating: 6, count: 65)
        let other = RemoteSudoApprovalDigest(
            session: "shop", purpose: "handoff.take-control", device: otherKey, nonce: Data(0..<16),
            expiresAt: Date(timeIntervalSince1970: 1_800_000_000.9))
        #expect(other.hexDigest != request.hexDigest)
    }
}
