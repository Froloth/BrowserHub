import ABCore
import ABProtocol
import Foundation
import NIOPosix
import Testing

@testable import ABDaemon

/// Hover, select, drag and scroll in the daemon: what the router refuses before a browser is needed,
/// which events a command causes, and what a recording keeps of a step. No browser starts here.
@Suite(.timeLimit(.minutes(1)))
struct AdvancedActionDaemonTests {
    private static let session = SessionID.default
    private static let secret = "correct-horse-battery-staple"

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

    /// A request the router refuses for its shape, and the message it answers with.
    private struct RefusedShape {
        var method: String
        var params: JSONValue
        var message: String

        init(_ method: String, _ params: JSONValue, _ message: String) {
            self.method = method
            self.params = params
            self.message = message
        }
    }

    private static let refusedShapes: [RefusedShape] = [
        RefusedShape(
            "page.select", ["session": "default", "target": "@e1", "values": []], "select needs at least one value"),
        RefusedShape(
            "page.scroll", ["session": "default", "target": "@e1", "x": 1, "y": 2],
            "scroll takes a target or a point, not both"),
        RefusedShape("page.scroll", ["session": "default", "x": 1], "scroll needs both x and y, or neither"),
        RefusedShape("page.hover", ["session": "default"], "page.hover requires the parameter target"),
        RefusedShape(
            "page.drag", ["session": "default", "source": "@e1"], "page.drag requires the parameter destination"),
        RefusedShape(
            "control.humanInput",
            ["session": "default", "owner": "cli", "action": "select", "target": "@e1", "values": []],
            "the human action select needs at least one value"),
        RefusedShape(
            "control.humanInput",
            ["session": "default", "owner": "cli", "action": "mouseClick", "x": 1, "y": 1, "clickCount": 3],
            "the human action mouseClick needs a clickCount of 1 or 2"),
        RefusedShape(
            "control.humanInput",
            ["session": "default", "owner": "cli", "action": "mouseDrag", "x": 1, "y": 1, "toX": 5],
            "the human action mouseDrag requires toY"),
        RefusedShape(
            "control.humanInput", ["session": "default", "owner": "cli", "action": "insertText"],
            "the human action insertText requires text")
    ]

    // MARK: - Router

    @Test func badShapesAreRefusedBeforeASessionIsLookedUp() async throws {
        let router = try Self.makeRouter()
        for refusal in Self.refusedShapes {
            let error = try await Self.failure(router, refusal.method, refusal.params)
            #expect(error?.code == .invalidArguments, "\(refusal.method): \(refusal.message)")
            #expect(error?.message == refusal.message, "\(refusal.method)")
        }
        let badTarget = try await Self.failure(router, "page.hover", ["session": "default", "target": "#bare"])
        #expect(badTarget?.code == .invalidArguments)
        let badTimeout = try await Self.failure(
            router, "page.drag", ["session": "default", "source": "@e1", "destination": "@e2", "timeoutMs": 0])
        #expect(badTimeout?.code == .invalidArguments)
    }

    @Test func wellFormedCommandsReachTheSessionLookup() async throws {
        let router = try Self.makeRouter()
        let wellFormed: [(String, JSONValue)] = [
            ("page.hover", ["session": "default", "target": "css=#menu"]),
            ("page.select", ["session": "default", "target": "@e2", "values": ["g"]]),
            ("page.drag", ["session": "default", "source": "@e1", "destination": "css=#slot"]),
            ("page.scroll", ["session": "default"]),
            ("page.scroll", ["session": "default", "x": 5, "y": 6, "deltaX": 0, "deltaY": -100])
        ]
        for (method, params) in wellFormed {
            #expect(try await Self.failure(router, method, params)?.code == .sessionNotFound, "\(method)")
        }
    }

    @Test func aPendingGateRefusesTheNewActionsAtOnce() async throws {
        let router = try Self.makeRouter()
        let gate = GateInfo(kind: .captcha, marker: "data-ab-gate", tab: .first)
        await router.sessions.control.update(Self.session) { lease in _ = lease.request(.gateDetected(gate)) }
        let calls: [(String, JSONValue)] = [
            ("page.hover", ["session": "default", "target": "@e1"]),
            ("page.select", ["session": "default", "target": "@e1", "values": ["a"]]),
            ("page.drag", ["session": "default", "source": "@e1", "destination": "@e2"]),
            ("page.scroll", ["session": "default"])
        ]
        for (method, params) in calls {
            let refused = try await Self.failure(router, method, params)
            #expect(refused?.code == .humanRequired, "\(method)")
            #expect(refused?.details?["gate"] == "captcha", "\(method)")
        }
    }

    // MARK: - Events

    @Test func actionEventsNameTheMethodAndNeverTheValuesOrPoints() {
        let result: JSONValue = ["tab": "t1", "url": "https://example.test/", "navigated": false]
        for method in [RPCMethod.pageHover, .pageSelect, .pageDrag, .pageScroll] {
            let events = CommandEvents.events(after: method, session: Self.session, result: result)
            #expect(events.map(\.kind) == [.actionCompleted], "\(method.rawValue)")
            #expect(events.first?.text == method.rawValue)
            #expect(events.first?.tab == .first)
        }
        let navigated: JSONValue = ["tab": "t1", "url": "https://example.test/next", "navigated": true]
        let kinds = CommandEvents.events(after: .pageDrag, session: Self.session, result: navigated).map(\.kind)
        #expect(kinds == [.actionCompleted, .navigated])
    }

    // MARK: - Recording

    @Test func theNewMethodsAreRecorded() {
        for method in [RPCMethod.pageHover, .pageSelect, .pageDrag, .pageScroll] {
            #expect(Router.recordedMethods.contains(method), "\(method.rawValue)")
        }
    }

    @Test func aRecordedRefCarriesTheSelectorsCapturedBeforeTheAction() throws {
        let capture = RecordingCapture(
            fallbackTargets: [.css(#"[data-testid="save"]"#), try ActionTarget(parsing: "role=button[name=Save]")],
            destinationFallbacks: [.css("#done")])
        let click = try #require(
            Router.recordedStep(.pageClick, params: ["session": "default", "target": "@e4"], capture: capture))
        #expect(click.target == .elementRef(4))
        #expect(click.fallbackTargets == capture.fallbackTargets)
        #expect(click.destinationFallbacks == nil)

        let drag = try #require(
            Router.recordedStep(
                .pageDrag, params: ["session": "default", "source": "@e4", "destination": "@e9", "tab": "t1"],
                capture: capture))
        #expect(drag.method == "page.drag" && drag.tab == .first)
        #expect(drag.target == .elementRef(4) && drag.destination == .elementRef(9))
        #expect(drag.fallbackTargets == capture.fallbackTargets)
        #expect(drag.destinationFallbacks == [.css("#done")])

        // A selector is already resilient: it gets no fallbacks, even when the capture holds some.
        let mixed = try #require(
            Router.recordedStep(
                .pageDrag, params: ["session": "default", "source": "css=#card", "destination": "@e9"],
                capture: capture))
        #expect(mixed.fallbackTargets == nil)
        #expect(mixed.destinationFallbacks == [.css("#done")])
        // Without a capture, or with an empty one, the ref is recorded alone.
        for empty in [nil, RecordingCapture()] {
            let bare = try #require(
                Router.recordedStep(.pageHover, params: ["session": "default", "target": "@e4"], capture: empty))
            #expect(bare.target == .elementRef(4) && bare.fallbackTargets == nil)
        }
    }

    @Test func pointerStepsKeepWhatAReplayNeeds() throws {
        let select = try #require(
            Router.recordedStep(
                .pageSelect, params: ["session": "default", "target": "css=#color", "values": ["g", "Sunny"]],
                capture: RecordingCapture()))
        #expect(select.target == .css("#color") && select.values == ["g", "Sunny"])
        #expect(select.value == nil && select.text == nil && !select.isRedacted)

        let scroll = try #require(
            Router.recordedStep(
                .pageScroll, params: ["session": "default", "x": 10, "y": 20, "deltaY": -150],
                capture: RecordingCapture()))
        #expect(scroll.target == nil && scroll.x == 10 && scroll.y == 20)
        #expect(scroll.deltaX == nil && scroll.deltaY == -150)
        let overTarget = try #require(
            Router.recordedStep(
                .pageScroll, params: ["session": "default", "target": "@e3"],
                capture: RecordingCapture(fallbackTargets: [.css("#scroller")])))
        #expect(overTarget.target == .elementRef(3) && overTarget.fallbackTargets == [.css("#scroller")])
        #expect(overTarget.deltaY == nil)

        // Params that do not decode make no step.
        #expect(Router.recordedStep(.pageSelect, params: ["session": "default", "target": "@e1"], capture: nil) == nil)
        #expect(Router.recordedStep(.pageDrag, params: ["session": "default", "source": "@e1"], capture: nil) == nil)
    }

    /// The value of a fill is kept only when the capture read the field and found it unprotected.
    @Test func typedTextIsWithheldUnlessTheCaptureClearedTheField() throws {
        let fill: JSONValue = ["session": "default", "target": "@e2", "value": .string(Self.secret)]
        let typed: JSONValue = ["session": "default", "target": "@e2", "text": .string(Self.secret)]
        let cleared = RecordingCapture(isProtected: false, fallbackTargets: [.css("#email")])
        let kept = try #require(Router.recordedStep(.pageFill, params: fill, capture: cleared))
        #expect(kept.value == Self.secret && !kept.isRedacted)
        #expect(kept.fallbackTargets == [.css("#email")])
        #expect(try #require(Router.recordedStep(.pageType, params: typed, capture: cleared)).text == Self.secret)

        // No capture, a capture that could not read the page, and a password field all withhold the text.
        for capture in [nil, RecordingCapture(), RecordingCapture(isProtected: true)] {
            for (method, params) in [(RPCMethod.pageFill, fill), (.pageType, typed)] {
                let step = try #require(Router.recordedStep(method, params: params, capture: capture))
                #expect(step.isRedacted, "\(method.rawValue)")
                #expect(step.value == nil && step.text == nil)
                let encoded = String(bytes: try JSONCoding.encode(step), encoding: .utf8) ?? ""
                #expect(!encoded.contains("correct-horse"))
            }
        }
        // A named secret stays a name whatever the capture says.
        let named: JSONValue = [
            "session": "default", "target": "@e2", "value": .string(Self.secret), "secretEnv": "AB_SECRET",
            "secret": true
        ]
        let step = try #require(Router.recordedStep(.pageFill, params: named, capture: cleared))
        #expect(step.secretEnv == "AB_SECRET" && step.isRedacted && step.value == nil)
    }

    @Test func aHumanStepIsOnlyAMarker() throws {
        let params: JSONValue = [
            "session": "default", "owner": "cli", "action": "insertText", "text": .string(Self.secret)
        ]
        let capture = RecordingCapture(isProtected: false, fallbackTargets: [.css("#x")])
        let marker = try #require(Router.recordedStep(.controlHumanInput, params: params, capture: capture))
        #expect(marker.method == "control.humanInput" && marker.isRedacted)
        #expect(String(bytes: try JSONCoding.encode(marker), encoding: .utf8)
            == #"{"method":"control.humanInput","redacted":true}"#)
    }
}
