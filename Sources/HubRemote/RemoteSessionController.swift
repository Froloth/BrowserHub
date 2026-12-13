internal import ABCore
internal import ABProtocol
internal import ABRemote
internal import Foundation

struct RemoteSessionSettings: Sendable {
    var framePollInterval: Duration = .milliseconds(33)
    /// Frames sent and not yet acknowledged before the pump waits for the phone.
    var maxUnackedFrames = 3
    var jpegQuality = 0.72
    /// How long an approval request is valid, in seconds.
    var approvalTTL: TimeInterval = 60
    var screencastMaxWidth = 1280
    var screencastMaxHeight = 800
    /// A phone that sends nothing for this long is disconnected, and its session goes back to the agent.
    var heartbeatTimeout: Duration = .seconds(30)
}

/// What every connection of one bridge shares.
struct RemoteBridgeContext: Sendable {
    var macName: String
    var daemon: any RemoteDaemonLink
    /// Nil only with `--no-remotesudo`: the phone then takes control without a RemoteSudo approval.
    var gate: (any RemoteApprovalGate)?
    var settings = RemoteSessionSettings()
    /// Status lines. Typed text, frames, cookies and keys never reach it.
    var log: @Sendable (String) -> Void = { _ in }
}

typealias RemoteMessageSink = @Sendable (RemoteServerMessage) async throws -> Void

/// The phone's control of one session at a time, for one authenticated connection.
///
/// The phone never learns the lease owner: the controller mints `rm-<device>-<random>` for each takeover and
/// uses it for every `control.humanInput`. When the connection ends the controller releases a held button,
/// stops the screencast and hands the session back, so no session stays with a phone that is gone.
actor RemoteSessionController {
    private struct ActiveControl {
        var session: SessionID
        var owner: ControlOwner
        var pointer = RemotePointerState()
        var lastSentSequence = 0
        var unacked: [Int] = []
        var lastPageState: RemoteServerMessage?
        var lastTabs: (count: Int, active: TabID?)?
        var revision = 0
    }

    private let device: PairedMobileDevice
    private let context: RemoteBridgeContext
    private let send: RemoteMessageSink
    private var active: ActiveControl?
    private var pump: Task<Void, Never>?
    private var statePoll: Task<Void, Never>?
    private var disconnected = false

    init(device: PairedMobileDevice, context: RemoteBridgeContext, send: @escaping RemoteMessageSink) {
        self.device = device
        self.context = context
        self.send = send
    }

    private var daemon: any RemoteDaemonLink { context.daemon }

    /// `welcome`, then the list of sessions.
    func start() async throws {
        try await send(.welcome(macName: context.macName, requiresRemoteSudo: context.gate != nil))
        try await sendHandoffs()
    }

    /// Runs one message and answers a failure with `error` for its `seq`.
    func handle(_ envelope: RemoteClientEnvelope) async {
        do {
            try await route(envelope)
        } catch {
            let failure = Self.failure(error)
            try? await send(.error(seq: envelope.seq, code: failure.code, message: failure.message))
        }
    }

    func acknowledge(_ sequence: Int) {
        active?.unacked.removeAll { $0 <= sequence }
    }

    /// The connection is gone: an approval that is still pending no longer leads to a takeover.
    func markDisconnected() {
        disconnected = true
    }

    /// Gives the session back. Call it once the worker that runs ``handle(_:)`` has finished.
    func close() async {
        disconnected = true
        await releaseControl()
    }

    private func route(_ envelope: RemoteClientEnvelope) async throws {
        switch envelope.message {
        case .hello, .heartbeat, .frameAck:
            return
        case .listHandoffs:
            try await sendHandoffs()
        case .takeControl(let name):
            try await takeControl(try Self.sessionID(name))
        case .handBack(let name):
            try await handBack(try Self.sessionID(name), seq: envelope.seq)
        case .listTabs:
            try await sendTabs()
        default:
            try await input(envelope)
        }
    }

    private func takeControl(_ session: SessionID) async throws {
        if active?.session == session {
            try await send(.controlState(session: session.rawValue, phase: "controlling", detail: "already"))
            return
        }
        if let previous = await releaseControl() {
            try await send(.controlState(session: previous.rawValue, phase: "handedBack", detail: nil))
        }
        let lease = try await approve(session)
        guard !disconnected else { return }
        let owner = try Self.mintOwner(for: device.id)
        if let lease, let gate = context.gate {
            // Spent immediately before the takeover: the approval covers exactly one handoff.
            try await gate.consumeHandoff(leaseId: lease.leaseID, parametersDigest: lease.parametersDigest)
        }
        guard !disconnected else { return }
        let takeover = ControlTakeoverParams(session: session, owner: owner, headed: false)
        _ = try await daemon.call(.controlTakeover, takeover, as: ControlTakeoverResult.self)
        active = ActiveControl(session: session, owner: owner)
        context.log("\(device.name) took control of session \(session)")
        do {
            try await startScreencast()
        } catch {
            await releaseControl()
            throw error
        }
        try await send(.controlState(session: session.rawValue, phase: "controlling", detail: nil))
        startPump()
        await publishPageState(force: true)
        guard active?.owner == owner else { return }
        statePoll = Task { [weak self] in
            while (try? await Task.sleep(for: .milliseconds(1500))) != nil {
                guard let self else { return }
                await self.publishPageState()
            }
        }
    }

    /// The RemoteSudo approval, or nil without a gate. The phone shows the pending card first.
    private func approve(_ session: SessionID) async throws -> RemoteHandoffLease? {
        guard let gate = context.gate else { return nil }
        let expiresAt = Date().addingTimeInterval(context.settings.approvalTTL)
        let summary = RemoteSudoApprovalClient.summary(session: session.rawValue, device: device)
        try await send(.approvalPending(session: session.rawValue, summary: summary, expiresAt: expiresAt))
        do {
            return try await gate.authorizeHandoff(
                session: session.rawValue, device: device, purpose: RemoteSudoApprovalClient.purpose,
                nonce: RemoteCrypto.randomBytes(count: RemoteCrypto.nonceLength), expiresAt: expiresAt)
        } catch {
            context.log("no approval for session \(session): \(error)")
            let detail = RemoteBridgeError.approvalDenied.message
            try await send(.controlState(session: session.rawValue, phase: "denied", detail: detail))
            throw RemoteBridgeError.approvalDenied
        }
    }

    private func handBack(_ session: SessionID, seq: UInt64) async throws {
        guard active?.session == session else { throw RemoteBridgeError.notControlling }
        await releaseControl()
        try await send(.controlState(session: session.rawValue, phase: "handedBack", detail: nil))
        try await send(.inputResult(seq: seq, summary: "human handed back control"))
        try await sendHandoffs()
    }

    /// Releases a held button, stops the screencast and hands the session back. Returns the session.
    @discardableResult
    private func releaseControl() async -> SessionID? {
        guard let control = active else { return nil }
        active = nil
        pump?.cancel()
        pump = nil
        statePoll?.cancel()
        statePoll = nil
        if control.pointer.buttonHeld, let point = control.pointer.lastPoint {
            var release = HumanInputParams(session: control.session, owner: control.owner, action: .mouseUp)
            release.x = point.x
            release.y = point.y
            _ = try? await daemon.call(.controlHumanInput, release, as: HumanInputResult.self)
        }
        let stop = ScreencastParams(session: control.session, action: .stop)
        _ = try? await daemon.call(.pageScreencast, stop, as: ScreencastResult.self)
        let handback = ControlHandbackParams(session: control.session, owner: control.owner)
        _ = try? await daemon.call(.controlHandback, handback, as: ControlHandbackResult.self)
        context.log("session \(control.session) went back to the agent")
        return control.session
    }

    private func input(_ envelope: RemoteClientEnvelope) async throws {
        guard let control = active else { throw RemoteBridgeError.notControlling }
        guard let params = try RemoteInputPlanner.humanInput(
            for: envelope.message, session: control.session, owner: control.owner, pointer: control.pointer)
        else { return }
        notePointer(params, completed: false)
        let result = try await daemon.call(.controlHumanInput, params, as: HumanInputResult.self)
        notePointer(params, completed: true)
        if params.action == .tabSwitch { try await startScreencast() }
        if case .pointerMove = envelope.message { return }
        try await send(.inputResult(seq: envelope.seq, summary: result.summary))
        switch envelope.message {
        case .tap, .pointerUp, .insertText, .key, .navigate, .openURL, .switchTab:
            await publishPageState()
        default: break
        }
    }

    /// A press counts as held before the daemon answers, so a lost answer still gets a release at the end.
    private func notePointer(_ params: HumanInputParams, completed: Bool) {
        guard active?.owner == params.owner else { return }
        if let x = params.x, let y = params.y { active?.pointer.lastPoint = (x, y) }
        if params.action == .mouseDown, !completed { active?.pointer.buttonHeld = true }
        if params.action == .mouseUp, completed { active?.pointer.buttonHeld = false }
    }

    private func sendHandoffs() async throws {
        try await send(.handoffs(try await RemoteHandoffCatalog.handoffs(daemon)))
    }
}

// MARK: - Live page state

extension RemoteSessionController {
    private func sendTabs() async throws {
        guard let control = active else { throw RemoteBridgeError.notControlling }
        let result = try await daemon.call(.tabList, TabListParams(session: control.session), as: TabListResult.self)
        guard active?.owner == control.owner else { return }
        try await sendTabs(result.tabs)
    }

    private func sendTabs(_ tabs: [TabInfo]) async throws {
        active?.lastTabs = (tabs.count, tabs.first(where: \.active)?.id)
        try await send(RemoteHandoffCatalog.tabsMessage(tabs))
    }

    /// A newer input can supersede a poll while the daemon is answering.
    private func publishPageState(force: Bool = false) async {
        active?.revision += 1
        guard let control = active, !Task.isCancelled else { return }
        let params = TabListParams(session: control.session)
        guard let tabs = try? await daemon.call(.tabList, params, as: TabListResult.self).tabs,
              active?.owner == control.owner, active?.revision == control.revision else { return }
        let selected = tabs.first(where: \.active)
        if active?.lastTabs?.count != tabs.count || active?.lastTabs?.active != selected?.id {
            try? await sendTabs(tabs)
        }
        let query = ControlStatusParams(session: control.session, owner: control.owner)
        guard let status = try? await daemon.call(.controlStatus, query, as: ControlStatusResult.self),
              active?.owner == control.owner, active?.revision == control.revision else { return }
        let gate = status.liveGate ?? status.gate
        let shown = selected ?? tabs.first
        let state = RemoteServerMessage.pageState(
            session: control.session.rawValue, url: String((shown?.url ?? "").prefix(2048)),
            title: String((shown?.title ?? "").prefix(RemoteHandoffCatalog.maxTitleLength)),
            gateKind: gate?.kind.rawValue, gateMarker: gate?.marker, tabCount: tabs.count)
        guard force || active?.lastPageState != state else { return }
        active?.lastPageState = state
        try? await send(state)
    }
}

// MARK: - Screencast

extension RemoteSessionController {
    /// Starts the stream of the active tab. Sequences count again from the start.
    private func startScreencast() async throws {
        guard let control = active else { return }
        var params = ScreencastParams(session: control.session, action: .start)
        params.maxWidth = context.settings.screencastMaxWidth
        params.maxHeight = context.settings.screencastMaxHeight
        let result = try await daemon.call(.pageScreencast, params, as: ScreencastResult.self)
        guard active?.owner == control.owner else { return }
        active?.lastSentSequence = 0
        active?.unacked = []
        if let width = result.viewportWidth, let height = result.viewportHeight {
            active?.pointer.viewport = ViewportSize(width: width, height: height)
        }
    }

    private func startPump() {
        pump?.cancel()
        let interval = context.settings.framePollInterval
        pump = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, await self.pumpFrame() else { return }
            }
        }
    }

    /// Sends the latest frame when it is new and the phone has room for it. False ends the pump.
    private func pumpFrame() async -> Bool {
        guard let control = active, !Task.isCancelled else { return false }
        guard control.unacked.count < context.settings.maxUnackedFrames else { return true }
        let params = ScreencastParams(session: control.session, action: .frame)
        guard let result = try? await daemon.call(.pageScreencast, params, as: ScreencastResult.self),
              result.sequence > 0, result.sequence != control.lastSentSequence,
              let encoded = result.imageBase64, let png = Data(base64Encoded: encoded),
              let frame = RemoteFrameTranscoder.jpeg(fromPNG: png, quality: context.settings.jpegQuality)
        else { return true }
        guard active?.owner == control.owner, active?.lastSentSequence == control.lastSentSequence else {
            return active != nil
        }
        let viewport = Self.viewport(of: result, frame: frame)
        active?.pointer.viewport = viewport
        active?.lastSentSequence = result.sequence
        active?.unacked.append(result.sequence)
        let message = RemoteServerMessage.frame(
            sequence: result.sequence, jpeg: frame.jpeg, pixelWidth: frame.pixelWidth,
            pixelHeight: frame.pixelHeight, viewport: viewport)
        return (try? await send(message)) != nil
    }

    private static func viewport(of result: ScreencastResult, frame: RemoteJPEGFrame) -> ViewportSize {
        guard let width = result.viewportWidth, let height = result.viewportHeight, width > 0, height > 0 else {
            return ViewportSize(width: Double(frame.pixelWidth), height: Double(frame.pixelHeight))
        }
        return ViewportSize(width: width, height: height)
    }
}

// MARK: - Names and errors

extension RemoteSessionController {
    static func sessionID(_ name: String) throws(RemoteBridgeError) -> SessionID {
        guard let session = try? SessionID(name) else { throw .invalidSession }
        return session
    }

    /// `rm-<first 8 of the device id>-<8 random hex>`. It stays on the Mac.
    static func mintOwner(for deviceID: UUID) throws -> ControlOwner {
        let device = deviceID.uuidString.lowercased().prefix(8)
        let random = RemoteCrypto.randomBytes(count: 4).map { String(format: "%02x", $0) }.joined()
        return try ControlOwner("rm-\(device)-\(random)")
    }

    /// The code and message the phone sees. Daemon errors about input are already redacted.
    static func failure(_ error: any Error) -> (code: String, message: String) {
        switch error {
        case let bridge as RemoteBridgeError: (bridge.code, bridge.message)
        case let daemon as ABError: (daemon.code.rawValue, daemon.message)
        case let sudo as RemoteSudoError: ("approval_unavailable", sudo.description)
        default: ("internal_error", "the Mac could not complete the request")
        }
    }
}
