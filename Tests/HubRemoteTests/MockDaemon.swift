import ABCore
import ABProtocol
import ABRemote
import CoreGraphics
import Foundation
@testable import HubRemote
import ImageIO
import Synchronization

/// One request the bridge sent to the daemon.
struct DaemonCall: Sendable, Equatable {
    var method: RPCMethod
    var params: JSONValue?

    var action: String? { params?["action"]?.stringValue }
    var owner: String? { params?["owner"]?.stringValue }
}

/// A daemon with one session, `work`, on one tab. It answers every method the bridge uses and records each call.
final class MockDaemon: RemoteDaemonLink {
    /// True makes every `page.screencast frame` a new frame; false repeats sequence 1.
    let advancingFrames: Bool
    private let calls = Mutex<[DaemonCall]>([])
    let liveGate = Mutex<GateInfo?>(GateInfo(kind: .captcha, marker: "frame:challenges"))
    let tabs = Mutex([TabInfo(id: .first, url: "https://example.com/", title: "Example", active: true)])
    private let frameSequence = Mutex(0)

    init(advancingFrames: Bool = false) {
        self.advancingFrames = advancingFrames
    }

    var recorded: [DaemonCall] { calls.withLock { $0 } }

    func calls(_ method: RPCMethod) -> [DaemonCall] {
        recorded.filter { $0.method == method }
    }

    /// Human input actions in order.
    var humanActions: [String] {
        calls(.controlHumanInput).compactMap(\.action)
    }

    /// Waits up to five seconds for `condition`.
    func wait(_ what: String, until condition: @Sendable (MockDaemon) -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(self) {
            guard ContinuousClock.now < deadline else { throw TestTimeout(what: what) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func call(_ method: RPCMethod, params: JSONValue?) async throws -> JSONValue {
        await Task.yield()
        calls.withLock { $0.append(DaemonCall(method: method, params: params)) }
        if method == .tabList {
            return try JSONValue(encoding: TabListResult(tabs: tabs.withLock { $0 }))
        }
        if method == .controlStatus, let name = params?["owner"]?.stringValue {
            let owner = try ControlOwner(name)
            let status = ControlStatusResult(
                session: try SessionID("work"), state: .humanControl(owner: owner, preTakeoverURL: ""),
                heldBy: owner, liveGate: liveGate.withLock { $0 })
            return try JSONValue(encoding: status)
        }
        return try Self.json(try answer(method, params: params))
    }

    private func answer(_ method: RPCMethod, params: JSONValue?) throws -> String {
        switch method {
        case .sessionList:
            return #"{"sessions":[{"id":"work","state":"running","browser":"#
                + #"{"product":"Chrome/1","protocolVersion":"1.3","pid":1,"headless":true}}]}"#
        case .controlStatus:
            return #"{"session":"work","state":"handoffRequested","reason":"gateDetected","#
                + #""gate":{"kind":"captcha","marker":"frame:challenges"}}"#
        case .controlTakeover:
            return #"{"session":"work","state":"humanControl","changed":true,"relaunched":false,"headless":true}"#
        case .controlHandback:
            return #"{"session":"work","state":"agentControl","urlChanged":false,"forced":false,"clearedTabs":0}"#
        case .controlHumanInput:
            let action = params?["action"]?.stringValue ?? "?"
            return #"{"tab":"t1","url":"https://example.com/","generation":1,"navigated":false,"#
                + #""summary":"human \#(action)"}"#
        case .pageScreencast:
            return screencast(params?["action"]?.stringValue)
        default:
            throw ABError(.invalidArguments, "the mock daemon does not answer \(method.rawValue)")
        }
    }

    private func screencast(_ action: String?) -> String {
        guard action == "frame" else {
            return #"{"tab":"t1","active":\#(action == "start"),"sequence":0,"#
                + #""viewportWidth":1000,"viewportHeight":500}"#
        }
        let sequence = frameSequence.withLock { value in
            value = advancingFrames ? value + 1 : 1
            return value
        }
        return #"{"tab":"t1","active":true,"sequence":\#(sequence),"imageBase64":"\#(TestImages.pngBase64)","#
            + #""pixelWidth":8,"pixelHeight":4,"viewportWidth":1000,"viewportHeight":500}"#
    }

    private static func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }
}

/// A RemoteSudo stand-in. It computes the digest as RemoteSudo's caller does and records both calls.
final class MockGate: RemoteApprovalGate {
    struct Authorization: Sendable, Equatable {
        var session: String
        var digest: String
    }

    let approves: Bool
    /// The daemon whose takeovers are counted when a lease is spent.
    let daemon: MockDaemon?
    private let authorizations = Mutex<[Authorization]>([])
    private let consumptions = Mutex<[String]>([])
    private let takeoversAtConsume = Mutex<[Int]>([])

    init(approves: Bool, daemon: MockDaemon? = nil) {
        self.approves = approves
        self.daemon = daemon
    }

    /// How many takeovers the daemon had seen when each lease was spent.
    var takeoversBeforeConsume: [Int] { takeoversAtConsume.withLock { $0 } }

    var authorized: [Authorization] { authorizations.withLock { $0 } }
    var consumed: [String] { consumptions.withLock { $0 } }

    func authorizeHandoff(
        session: String, device: PairedMobileDevice, purpose: String, nonce: Data, expiresAt: Date
    ) async throws -> RemoteHandoffLease {
        await Task.yield()
        let digest = RemoteSudoApprovalDigest(
            session: session, purpose: purpose, device: device, nonce: nonce, expiresAt: expiresAt
        ).hexDigest
        authorizations.withLock { $0.append(Authorization(session: session, digest: digest)) }
        guard approves else { throw RemoteSudoError.refused(code: "approval_denied", message: "denied") }
        return RemoteHandoffLease(
            leaseID: "LEASE-1", authMethod: "remote_ios_device_key", parametersDigest: digest,
            expiresAt: expiresAt, approvedByDevice: "Test iPhone")
    }

    func consumeHandoff(leaseId: String, parametersDigest: String) async throws {
        try Task.checkCancellation()
        await Task.yield()
        consumptions.withLock { $0.append("\(leaseId)/\(parametersDigest)") }
        let takeovers = daemon?.calls(.controlTakeover).count ?? 0
        takeoversAtConsume.withLock { $0.append(takeovers) }
    }
}

struct TestTimeout: Error, CustomStringConvertible {
    var what: String

    var description: String { "timed out waiting for \(what)" }
}

enum TestImages {
    /// An 8 by 4 PNG, as the daemon's screencast sends frames.
    static let png: Data = {
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let output = NSMutableData()
        guard let context = CGContext(
            data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 32, space: space, bitmapInfo: info),
            let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
        else { return Data() }
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        guard let image = context.makeImage() else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        _ = CGImageDestinationFinalize(destination)
        return output as Data
    }()

    static let pngBase64 = png.base64EncodedString()
}
