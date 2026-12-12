import ABCore
import ABProtocol
import Foundation
import NIOPosix
import Testing

@testable import ABDaemon

/// The control lease in the daemon: waiting for a lease to change, and what the router lets through.
/// No browser starts here; the lease of a session is set directly.
@Suite(.timeLimit(.minutes(1)))
struct ControlLeaseDaemonTests {
    private static let session = SessionID.default
    private static let gate = GateInfo(kind: .captcha, marker: "data-ab-gate", tab: .first)

    private static func makeRouter() throws -> Router {
        let paths = try AppPaths.resolve(
            environment: ["FROLOTH_BROWSER_HOME": "/nonexistent/froloth-browser-tests"], userHome: "/nonexistent")
        return Router(
            configuration: try DaemonConfiguration(paths: paths, buildID: "test-build", environment: [:]),
            sessions: SessionManager(paths: paths, environment: [:], group: .singleton),
            shutdown: ShutdownRequest())
    }

    /// The error a request ends in, or nil when it succeeds.
    private static func failure(_ router: Router, _ method: String, _ params: JSONValue) async throws -> ABError? {
        var greeted = false
        let hello: JSONValue = ["protocolVersion": .number(Double(ProtocolVersion.current)), "clientBuild": "test"]
        _ = await router.respond(
            to: try RPCCodec.encode(RPCRequest(id: 1, method: "hello", params: hello)), greeted: &greeted)
        let frame = try RPCCodec.encode(RPCRequest(id: 2, method: method, params: params))
        do {
            _ = try await router.respond(to: frame, greeted: &greeted).response.get()
            return nil
        } catch {
            return error
        }
    }

    private static func takeOver(_ coordinator: SessionControlCoordinator, owner: ControlOwner = .cli) async throws {
        try await coordinator.update(session) { lease throws(ABError) in
            _ = try lease.takeOver(owner: owner, preTakeoverURL: "https://before.test/")
        }
    }

    // MARK: - Coordinator

    @Test func settleReturnsAtOnceWhenThereIsNothingToWaitFor() async {
        let coordinator = SessionControlCoordinator()
        let clock = ContinuousClock()
        let started = clock.now
        let settled = await coordinator.settle(Self.session, timeout: .seconds(30)) { $0.isHumanControlled }
        #expect(settled.lease.state == .agentControl)
        #expect(settled.epoch == 0)
        #expect(clock.now - started < .seconds(5))
        #expect(await coordinator.waiterCount == 0)
    }

    @Test func aWaiterWakesWhenTheLeaseIsReleasedAndSeesWhetherTheURLChanged() async throws {
        let coordinator = SessionControlCoordinator()
        try await Self.takeOver(coordinator)
        let waiter = Task {
            await coordinator.settle(Self.session, timeout: .seconds(30)) { $0.isHumanControlled }
        }
        while await coordinator.waiterCount == 0 {
            await Task.yield()
        }
        let released = try await coordinator.release(
            Self.session, owner: .cli, force: false, currentURL: "https://after.test/")
        #expect(released.urlChanged)
        #expect(released.release.preTakeoverURL == "https://before.test/")
        let settled = await waiter.value
        #expect(settled.lease.state == .agentControl)
        #expect(settled.lastURLChanged == true)
        #expect(settled.epoch == 2)
        #expect(await coordinator.waiterCount == 0)
    }

    @Test func aWaitEndsAtItsTimeoutWithThePersonStillInControl() async throws {
        let coordinator = SessionControlCoordinator()
        try await Self.takeOver(coordinator)
        let clock = ContinuousClock()
        let started = clock.now
        let settled = await coordinator.settle(Self.session, timeout: .milliseconds(120)) { $0.isHumanControlled }
        let elapsed = clock.now - started
        #expect(settled.lease.isHumanControlled)
        #expect(elapsed >= .milliseconds(110))
        #expect(elapsed < .seconds(10))
        // The waiter that timed out is gone: nothing is left parked.
        #expect(await coordinator.waiterCount == 0)
    }

    @Test func aCancelledWaiterAndAClosedSessionLeaveNothingParked() async throws {
        let coordinator = SessionControlCoordinator()
        try await Self.takeOver(coordinator)
        let cancelled = Task {
            await coordinator.settle(Self.session, timeout: .seconds(30)) { $0.isHumanControlled }
        }
        let closed = Task {
            await coordinator.settle(Self.session, timeout: .seconds(30)) { $0.isHumanControlled }
        }
        while await coordinator.waiterCount < 2 {
            await Task.yield()
        }
        cancelled.cancel()
        #expect(await cancelled.value.lease.isHumanControlled)

        await coordinator.reset(Self.session)
        let afterClose = await closed.value
        #expect(afterClose.lease.state == .agentControl)
        #expect(afterClose.lastURLChanged == nil)
        #expect(await coordinator.waiterCount == 0)
    }

    @Test func theLeaseIsReadAgainAfterEveryWake() async throws {
        let coordinator = SessionControlCoordinator()
        try await Self.takeOver(coordinator)
        let other = try ControlOwner("second")
        let waiter = Task {
            await coordinator.settle(Self.session, timeout: .seconds(30)) { $0.isHumanControlled }
        }
        while await coordinator.waiterCount == 0 {
            await Task.yield()
        }
        // Released and taken again before the waiter runs: it must not report the agent's turn.
        _ = try await coordinator.release(Self.session, owner: .cli, force: false, currentURL: "")
        try await Self.takeOver(coordinator, owner: other)
        while await coordinator.waiterCount == 0 {
            await Task.yield()
        }
        #expect(await coordinator.lease(of: Self.session).isHeld(by: other))
        _ = try await coordinator.release(Self.session, owner: other, force: false, currentURL: "")
        #expect(await waiter.value.lease.state == .agentControl)

        let refused = await #expect(throws: ABError.self) {
            try await Self.takeOver(coordinator)
            try await coordinator.requireAgent(Self.session)
        }
        #expect(refused?.code == .humanRequired)
    }

    // MARK: - Router admission

    @Test func mutatingCommandsWaitTheirTimeoutThenFailWithHumanRequired() async throws {
        let router = try Self.makeRouter()
        try await Self.takeOver(router.sessions.control)
        let clock = ContinuousClock()
        let started = clock.now
        let blocked = try await Self.failure(
            router, "page.click", ["session": "default", "target": "@e1", "timeoutMs": 150])
        let elapsed = clock.now - started
        #expect(blocked?.code == .humanRequired)
        #expect(blocked?.code.exitCode == .humanRequired)
        #expect(blocked?.retryable == true)
        #expect(blocked?.details?["control"] == "humanControl")
        #expect(elapsed >= .milliseconds(140))
        #expect(elapsed < .seconds(8))
        #expect(await router.sessions.control.waiterCount == 0)
    }

    @Test func readersAndExemptCommandsAreNotHeldBack() async throws {
        let router = try Self.makeRouter()
        try await Self.takeOver(router.sessions.control)
        let clock = ContinuousClock()
        let started = clock.now
        // None of these waits: each fails for the missing session, not for the lease.
        let snapshot = try await Self.failure(router, "page.snapshot", ["session": "default"])
        #expect(snapshot?.code == .sessionNotFound)
        let close = try await Self.failure(router, "session.close", ["session": "default"])
        #expect(close?.code == .sessionNotFound)
        let status = try await Self.failure(router, "control.status", ["session": "default"])
        #expect(status?.code == .sessionNotFound)
        let handback = try await Self.failure(router, "control.handback", ["session": "default"])
        #expect(handback?.code == .sessionNotFound)
        #expect(clock.now - started < .seconds(5))
    }

    @Test func aHeldBackCommandRunsAsSoonAsControlReturns() async throws {
        let router = try Self.makeRouter()
        let coordinator = router.sessions.control
        try await Self.takeOver(coordinator)
        let pending = Task {
            try await Self.failure(router, "page.click", ["session": "default", "target": "@e1", "timeoutMs": 60000])
        }
        while await coordinator.waiterCount == 0 {
            await Task.yield()
        }
        let clock = ContinuousClock()
        let started = clock.now
        _ = try await coordinator.release(Self.session, owner: .cli, force: false, currentURL: "")
        // Admitted now, the command goes on and finds that the session does not exist.
        #expect(try await pending.value?.code == .sessionNotFound)
        #expect(clock.now - started < .seconds(10))
    }

    @Test func aPendingGateRefusesPageActionsAtOnceButLetsTheAgentLeave() async throws {
        let router = try Self.makeRouter()
        await router.sessions.control.update(Self.session) { lease in _ = lease.request(.gateDetected(Self.gate)) }
        let clock = ContinuousClock()
        let started = clock.now
        for (method, params) in [
            ("page.click", ["session": "default", "target": "@e1", "timeoutMs": 60000] as JSONValue),
            ("page.fill", ["session": "default", "target": "@e1", "value": "x"]),
            ("page.type", ["session": "default", "target": "@e1", "text": "x"]),
            ("page.press", ["session": "default", "key": "Enter"]),
            ("page.eval", ["session": "default", "expression": "1"])
        ] {
            let refused = try await Self.failure(router, method, params)
            #expect(refused?.code == .humanRequired, "\(method)")
            #expect(refused?.details?["gate"] == "captcha", "\(method)")
            #expect(refused?.retryable == false, "\(method)")
        }
        #expect(clock.now - started < .seconds(5))
        let leave = try await Self.failure(router, "page.back", ["session": "default"])
        #expect(leave?.code == .sessionNotFound)
        let look = try await Self.failure(router, "page.snapshot", ["session": "default"])
        #expect(look?.code == .sessionNotFound)
    }

    @Test func humanInputChecksItsShapeBeforeAnythingRuns() async throws {
        let router = try Self.makeRouter()
        let unknown = try await Self.failure(
            router, "control.humanInput", ["session": "default", "owner": "cli", "action": "solve"])
        #expect(unknown?.code == .invalidArguments)
        let incomplete = try await Self.failure(
            router, "control.humanInput", ["session": "default", "owner": "cli", "action": "click"])
        #expect(incomplete?.message == "the human action click requires target")
        let badKey = try await Self.failure(
            router, "control.humanInput", ["session": "default", "owner": "cli", "action": "press", "key": "Bogus"])
        #expect(badKey?.code == .invalidArguments)
        let noSession = try await Self.failure(
            router, "control.humanInput", ["session": "default", "owner": "cli", "action": "reload"])
        #expect(noSession?.code == .sessionNotFound)
        let badWait = try await Self.failure(
            router, "control.waitHumanDone", ["session": "default", "timeoutMs": 0])
        #expect(badWait?.code == .invalidArguments)
    }

    // MARK: - Events

    @Test func controlEventsCarryReasonsAndGatesButNoPageContent() {
        let asked = CommandEvents.controlRequested(.agentRequested("need 2FA"), session: Self.session)
        #expect(asked.kind == .controlRequested)
        #expect(asked.text == "agentRequested: need 2FA")
        #expect(asked.gate == nil)
        let gated = CommandEvents.controlRequested(.gateDetected(Self.gate), session: Self.session)
        #expect(gated.text == "gateDetected: captcha")
        #expect(gated.gate == Self.gate)
        #expect(gated.tab == .first)
        #expect(gated.url == nil)
        #expect(CommandEvents.controlRequested(.humanRequested, session: Self.session).text == "humanRequested")

        let released = CommandEvents.controlReleased(urlChanged: true, session: Self.session)
        #expect(released.urlChanged == true)
        #expect(released.url == nil)
        #expect(released.text == nil)
        #expect(released.title == nil)
        #expect(released.tab == nil)
    }

    @Test func aHumanInputEventHoldsOnlyTheRedactedSummary() throws {
        let secret = "correct-horse-battery-staple"
        var params = HumanInputParams(session: Self.session, owner: .cli, action: .fill, tab: .first)
        params.target = .elementRef(2)
        params.text = Redacted(secret)
        let event = CommandEvents.humanInput(params)
        #expect(event.kind == .humanInput)
        #expect(event.text == "human typed 28 chars into @e2 [redacted]")
        #expect(event.tab == .first)
        #expect(event.url == nil)
        let encoded = try #require(String(bytes: try JSONCoding.encode(event), encoding: .utf8))
        #expect(!encoded.contains(secret))
        #expect(!encoded.contains("cli"))

        // Nothing a successful human action returns is turned into a URL-carrying event.
        let result: JSONValue = [
            "tab": "t1", "url": .string("https://bank.test/?token=\(secret)"), "navigated": true
        ]
        #expect(CommandEvents.events(after: .controlHumanInput, session: Self.session, result: result).isEmpty)
    }
}
