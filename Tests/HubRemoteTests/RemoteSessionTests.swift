import ABCore
import ABProtocol
import ABRemote
import CryptoKit
import Foundation
@testable import HubRemote
import Synchronization
import Testing

/// The SIGMA handshake (`0x10` to `0x12`) and the encrypted session over a real loopback TCP connection, against a
/// mock daemon and a mock RemoteSudo.
@Suite struct RemoteSessionTests {
    @Test func unknownAndRevokedPhonesAreRefused() async throws {
        let bridge = try await TestBridge.start()
        let stranger = TestPhone()
        let unknown = try await stranger.firstAnswer(port: bridge.port, tag: .authHello, try hello(stranger, bridge))
        #expect(try TestPhone.failure(in: unknown).code == "unknown_device")

        let revoked = TestPhone()
        try bridge.register(revoked)
        try bridge.store.updateRegistry { $0.revoke(id: revoked.deviceID) }
        let refused = try await revoked.firstAnswer(port: bridge.port, tag: .authHello, try hello(revoked, bridge))
        #expect(try TestPhone.failure(in: refused).code == "revoked_device")
        await bridge.stop()
    }

    @Test func takeoverStreamsFramesForwardsInputAndHandsBack() async throws {
        let daemon = MockDaemon()
        let gate = MockGate(approves: true, daemon: daemon)
        let bridge = try await TestBridge.start(daemon: daemon, gate: gate)
        let (phone, session) = try await bridge.connectedPhone()
        try await expectWelcomeAndHandoffs(session)

        try await takeControl(session)
        let frame = try await session.expect("frame") { message in
            if case let .frame(sequence, jpeg, width, height, viewport) = message {
                return FrameInfo(sequence: sequence, jpeg: jpeg, width: width, height: height, viewport: viewport)
            }
            return nil
        }
        #expect(frame.sequence == 1 && frame.width == 8 && frame.height == 4)
        #expect(frame.viewport == ViewportSize(width: 1000, height: 500))
        #expect(frame.jpeg.prefix(2) == Data([0xFF, 0xD8]), "frames reach the phone as JPEG")
        try await session.send(.frameAck(sequence: frame.sequence))

        try await sendInputs(session)
        try await session.send(.handBack(session: "work"))
        try await expectPhase(session, "handedBack")
        try await daemon.wait("handback") { !$0.calls(.controlHandback).isEmpty }

        try checkDaemonCalls(daemon, phone: phone)
        #expect(gate.authorized.map(\.session) == ["work"])
        #expect(gate.consumed == gate.authorized.map { "LEASE-1/\($0.digest)" })
        #expect(gate.takeoversBeforeConsume == [0], "the lease is spent before control.takeover")
        let owner = try #require(daemon.calls(.controlTakeover).first?.owner)
        let wire = try session.received.map { String(bytes: try RemoteWireCoder.encode($0), encoding: .utf8) ?? "" }
        #expect(!wire.contains { $0.contains(owner) }, "the lease owner never reaches the phone")
        #expect(!bridge.logLines.all.contains { $0.contains("hunter2") }, "typed text is never logged")
        session.close()
        await bridge.stop()
    }

    @Test func aDeniedApprovalNeverTakesControl() async throws {
        let daemon = MockDaemon()
        let bridge = try await TestBridge.start(daemon: daemon, gate: MockGate(approves: false))
        let (_, session) = try await bridge.connectedPhone()
        try await expectWelcomeAndHandoffs(session)
        let early = try await session.send(.tap(try point(0.5, 0.5), count: 1))
        #expect(try await errorCode(session, seq: early) == "not_controlling")

        let seq = try await session.send(.takeControl(session: "work"))
        _ = try await session.expect("approvalPending") { message in
            if case .approvalPending = message { return true }
            return nil
        }
        try await expectPhase(session, "denied")
        #expect(try await errorCode(session, seq: seq) == "approval_denied")
        #expect(daemon.calls(.controlTakeover).isEmpty)
        #expect(daemon.calls(.controlHumanInput).isEmpty)
        session.close()
        await bridge.stop()
    }

    @Test func aDisconnectReleasesTheButtonAndHandsBack() async throws {
        let daemon = MockDaemon()
        let bridge = try await TestBridge.start(daemon: daemon, gate: nil)
        let (_, session) = try await bridge.connectedPhone()
        let welcome = try await session.expect("welcome") { message in
            if case let .welcome(_, requiresRemoteSudo) = message { return requiresRemoteSudo }
            return nil
        }
        #expect(welcome == false)
        try await session.send(.takeControl(session: "work"))
        try await expectPhase(session, "controlling")
        let down = try await session.send(.pointerDown(try point(0.25, 0.5)))
        _ = try await inputResult(session, seq: down)

        session.close()
        try await daemon.wait("handback after disconnect") { !$0.calls(.controlHandback).isEmpty }
        let tail = daemon.recorded.suffix(3).map { "\($0.method.rawValue):\($0.action ?? "-")" }
        #expect(tail == ["control.humanInput:mouseUp", "page.screencast:stop", "control.handback:-"])
        let release = try #require(daemon.calls(.controlHumanInput).last)
        #expect(release.params?["x"] == .number(250) && release.params?["y"] == .number(250))
        await bridge.stop()
    }

    @Test func missedHeartbeatsHandTheSessionBack() async throws {
        let daemon = MockDaemon()
        var settings = RemoteSessionSettings()
        settings.heartbeatTimeout = .milliseconds(400)
        let bridge = try await TestBridge.start(daemon: daemon, gate: nil, settings: settings)
        let (_, session) = try await bridge.connectedPhone()
        try await session.send(.takeControl(session: "work"))
        try await expectPhase(session, "controlling")
        try await daemon.wait("handback after silence") { !$0.calls(.controlHandback).isEmpty }
        session.close()
        await bridge.stop()
    }

    @Test func pageStateFollowsTheLiveGateAndPopupTabs() async throws {
        let daemon = MockDaemon()
        let bridge = try await TestBridge.start(daemon: daemon, gate: nil)
        let (_, session) = try await bridge.connectedPhone()
        try await session.send(.takeControl(session: "work"))
        try await expectPage(session, kind: "captcha", marker: "frame:challenges")
        let owner = try #require(daemon.calls(.controlTakeover).first?.owner)
        #expect(daemon.calls(.controlStatus).last?.owner == owner)

        daemon.liveGate.withLock { $0 = GateInfo(kind: .auth, marker: "frame:login.taobao.com") }
        try await session.send(.tap(try point(0.5, 0.5), count: 1))
        try await expectPage(session, kind: "auth", marker: "frame:login.taobao.com")
        daemon.liveGate.withLock { $0 = nil }
        try await session.send(.key("Enter"))
        try await expectPage(session, kind: nil, marker: nil)

        // A popup can appear later without another phone input.
        let popup = TabInfo(id: try TabID(number: 2), url: "https://example.org/", title: "OAuth", active: false)
        daemon.tabs.withLock { $0.append(popup) }
        let ids = try await session.expect("popup tabs") { message in
            if case let .tabs(tabs, "t1") = message { return tabs.map(\.id) }
            return nil
        }
        #expect(ids == ["t1", "t2"])
        try await expectPage(session, kind: nil, marker: nil, count: 2)
        session.close()
        await bridge.stop()
    }

    @Test func switchingBetweenIdenticalPagesOnlyRepublishesTabs() async throws {
        let daemon = MockDaemon()
        var second = try #require(daemon.tabs.withLock { $0.first })
        second.id = try TabID(number: 2)
        second.active = false
        daemon.tabs.withLock { $0.append(second) }
        let messages = Mutex<[RemoteServerMessage]>([])
        let context = RemoteBridgeContext(macName: "Mac", daemon: daemon, gate: nil)
        let controller = RemoteSessionController(device: TestPhone().device, context: context) { message in
            messages.withLock { $0.append(message) }
        }
        await controller.handle(RemoteClientEnvelope(seq: 1, message: .takeControl(session: "work")))
        await controller.handle(RemoteClientEnvelope(seq: 2, message: .key("Enter")))
        daemon.tabs.withLock { tabs in
            tabs[0].active = false
            tabs[1].active = true
        }
        await controller.handle(RemoteClientEnvelope(seq: 3, message: .switchTab("t2")))
        await controller.close()
        let sent = messages.withLock { $0 }
        let selections = sent.compactMap { message -> String? in
            if case .tabs(_, let active) = message { return active }
            return nil
        }
        #expect(selections == ["t1", "t2"])
        #expect(sent.count { if case .pageState = $0 { true } else { false } } == 1)
    }

    @Test func framesWaitForAcknowledgements() async throws {
        let daemon = MockDaemon(advancingFrames: true)
        let bridge = try await TestBridge.start(daemon: daemon, gate: nil)
        let (_, session) = try await bridge.connectedPhone()
        try await session.send(.takeControl(session: "work"))
        let first = try await nextFrameSequence(session)
        let second = try await nextFrameSequence(session)
        let third = try await nextFrameSequence(session)
        #expect(second > first && third > second)
        let polls = daemon.calls(.pageScreencast).count { $0.action == "frame" }
        #expect(polls == 3)
        try await Task.sleep(for: .milliseconds(400))
        #expect(daemon.calls(.pageScreencast).count { $0.action == "frame" } == polls, "three frames wait for an ack")

        try await session.send(.frameAck(sequence: third))
        let fourth = try await nextFrameSequence(session)
        #expect(fourth > third)
        session.close()
        await bridge.stop()
    }
}

// MARK: - Steps

private struct FrameInfo: Sendable {
    var sequence: Int
    var jpeg: Data
    var width: Int
    var height: Int
    var viewport: ViewportSize
}

private func hello(_ phone: TestPhone, _ bridge: TestBridge) throws -> RemoteAuthClientHello {
    try RemoteHandshakeClient(
        deviceID: phone.deviceID, deviceSigningKey: phone.signingKey.publicKey.x963Representation,
        pinnedMacSigningKey: bridge.identity.signingPublicKey
    ).hello
}

private func point(_ x: Double, _ y: Double) throws -> NormalizedPoint {
    try #require(NormalizedPoint(u: x, v: y))
}

private func expectWelcomeAndHandoffs(_ session: PhoneSession) async throws {
    let welcome = try await session.expect("welcome") { message in
        if case let .welcome(macName, requiresRemoteSudo) = message { return "\(macName)/\(requiresRemoteSudo)" }
        return nil
    }
    #expect(welcome == "Test Mac/true")
    let handoffs = try await session.expect("handoffs") { message in
        if case .handoffs(let list) = message { return list }
        return nil
    }
    let work = try #require(handoffs.first)
    #expect(handoffs.count == 1 && work.session == "work" && work.backend == .chromium)
    #expect(work.state == "handoffRequested" && work.gateKind == "captcha" && work.reason == "gateDetected")
    #expect(work.title == "Example" && work.tabCount == 1)
}

private func takeControl(_ session: PhoneSession) async throws {
    try await session.send(.takeControl(session: "work"))
    let pending = try await session.expect("approvalPending") { message in
        if case let .approvalPending(name, summary, _) = message { return "\(name)|\(summary)" }
        return nil
    }
    #expect(pending == "work|Hand off BrowserHub session work to Test iPhone")
    try await expectPhase(session, "controlling")
    let active = try await session.expect("tabs") { message in
        if case let .tabs(tabs, active) = message { return "\(tabs.count)/\(active ?? "-")" }
        return nil
    }
    #expect(active == "1/t1")
}

private func sendInputs(_ session: PhoneSession) async throws {
    let tap = try await session.send(.tap(try point(0.5, 0.5), count: 1))
    #expect(try await inputResult(session, seq: tap) == "human mouseClick")
    try await session.send(.pointerDown(try point(0.1, 0.2)))
    try await session.send(.pointerMove(try point(0.3, 0.4)))
    let up = try await session.send(.pointerUp(try point(0.3, 0.4)))
    #expect(try await inputResult(session, seq: up) == "human mouseUp")
    let text = try await session.send(.insertText("hunter2"))
    #expect(try await inputResult(session, seq: text) == "human insertText")
    let key = try await session.send(.key("Enter"))
    #expect(try await inputResult(session, seq: key) == "human press")
}

private func checkDaemonCalls(_ daemon: MockDaemon, phone: TestPhone) throws {
    let takeover = try #require(daemon.calls(.controlTakeover).first)
    let owner = try #require(takeover.owner)
    #expect(owner.hasPrefix("rm-\(phone.deviceID.uuidString.lowercased().prefix(8))-") && owner.count == 20)
    #expect(takeover.params?["headed"] == .bool(false))
    let start = try #require(daemon.calls(.pageScreencast).first)
    #expect(start.action == "start" && start.params?["maxWidth"] == .number(1280))
    #expect(start.params?["maxHeight"] == .number(800))
    #expect(daemon.humanActions == ["mouseClick", "mouseDown", "mouseDragMove", "mouseUp", "insertText", "press"])
    let inputs = daemon.calls(.controlHumanInput)
    #expect(inputs.allSatisfy { $0.owner == owner })
    #expect(inputs[0].params?["x"] == .number(500) && inputs[0].params?["y"] == .number(250))
    #expect(inputs[1].params?["x"] == .number(100) && inputs[1].params?["y"] == .number(100))
    #expect(inputs[2].params?["x"] == .number(300) && inputs[2].params?["y"] == .number(200))
    #expect(inputs[4].params?["text"] == .string("hunter2"))
    #expect(daemon.calls(.controlHandback).map(\.owner) == [owner])
}

private func expectPhase(_ session: PhoneSession, _ phase: String) async throws {
    _ = try await session.expect("controlState \(phase)") { message in
        if case .controlState(_, phase, _) = message { return true }
        return nil
    }
}

private func inputResult(_ session: PhoneSession, seq: UInt64) async throws -> String {
    try await session.expect("inputResult \(seq)") { message in
        if case let .inputResult(answered, summary) = message, answered == seq { return summary }
        if case let .error(answered, code, _) = message, answered == seq { return "error \(code)" }
        return nil
    }
}

private func errorCode(_ session: PhoneSession, seq: UInt64) async throws -> String {
    try await session.expect("error \(seq)") { message in
        if case let .error(answered, code, _) = message, answered == seq { return code }
        return nil
    }
}

private func expectPage(_ session: PhoneSession, kind: String?, marker: String?, count: Int = 1) async throws {
    let state = try await session.expect("pageState") { message in
        if case .pageState = message { return message }
        return nil
    }
    #expect(state == .pageState(
        session: "work", url: "https://example.com/", title: "Example",
        gateKind: kind, gateMarker: marker, tabCount: count))
}

private func nextFrameSequence(_ session: PhoneSession) async throws -> Int {
    try await session.expect("frame") { message in
        if case let .frame(sequence, _, _, _, _) = message { return sequence }
        return nil
    }
}
