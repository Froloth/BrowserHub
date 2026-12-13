import ABCore
import ABProtocol
import Foundation
import Testing

@Suite struct ControlProtocolTests {
    private static let controlMethods: [RPCMethod] = [
        .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
        .controlHumanInput
    ]

    private static func input(_ action: HumanAction, _ change: (inout HumanInputParams) -> Void = { _ in })
    -> HumanInputParams {
        var params = HumanInputParams(session: .default, owner: .cli, action: action)
        change(&params)
        return params
    }

    @Test func controlMethodsHaveStableNamesAndAccurateMutatingFlags() {
        #expect(Self.controlMethods.map(\.rawValue) == [
            "control.status", "control.requestHuman", "control.takeover", "control.handback",
            "control.waitHumanDone", "control.humanInput"
        ])
        let mutating = Self.controlMethods.filter { CommandCatalog.descriptor(for: $0).isMutating }
        #expect(mutating == [.controlRequestHuman, .controlTakeover, .controlHandback, .controlHumanInput])
        for method in Self.controlMethods {
            #expect(CommandCatalog.descriptor(for: method).method == method)
        }
    }

    @Test func leaseExemptionsAndPageActingCommandsAreExactlyTheIntendedOnes() {
        #expect(CommandCatalog.leaseExemptMethods == [
            .controlRequestHuman, .controlTakeover, .controlHandback, .controlHumanInput, .sessionOpen,
            .sessionClose, .daemonStop
        ])
        #expect(CommandCatalog.pageActingMethods == [
            .pageClick, .pageFill, .pageType, .pagePress, .pageEval, .pageUpload, .pageHover, .pageSelect,
            .pageDrag, .pageScroll
        ])
        // Everything exempt or page-acting is a mutating command: the sets name no reader by mistake.
        for method in CommandCatalog.leaseExemptMethods.union(CommandCatalog.pageActingMethods) {
            #expect(CommandCatalog.descriptor(for: method).isMutating, "\(method.rawValue)")
        }
    }

    @Test func paramsOfTheTypedControlRequestsAreAccepted() throws {
        let owner = try ControlOwner("tui-7")
        try CommandCatalog.validate(
            try JSONValue(encoding: ControlStatusParams(session: .default, owner: owner)), for: .controlStatus)
        try CommandCatalog.validate(
            try JSONValue(encoding: ControlRequestHumanParams(session: .default, reason: "2FA")),
            for: .controlRequestHuman)
        try CommandCatalog.validate(
            try JSONValue(encoding: ControlTakeoverParams(session: .default, owner: owner, headed: true)),
            for: .controlTakeover)
        try CommandCatalog.validate(
            try JSONValue(encoding: ControlHandbackParams(session: .default, owner: owner, force: true)),
            for: .controlHandback)
        try CommandCatalog.validate(
            try JSONValue(encoding: ControlWaitParams(session: .default, timeoutMs: 500)), for: .controlWaitHumanDone)
        let typed = Self.input(.fill) { params in
            params.tab = .first
            params.target = .elementRef(2)
            params.text = Redacted("hunter2")
            params.timeoutMs = 1000
        }
        let encoded = try JSONValue(encoding: typed)
        try CommandCatalog.validate(encoded, for: .controlHumanInput)
        #expect(try encoded.decode(HumanInputParams.self) == typed)
        #expect(encoded["owner"] == "cli")
        #expect(encoded["action"] == "fill")

        let missingOwner: JSONValue = ["session": "default", "action": "back"]
        let error = #expect(throws: ABError.self) {
            try CommandCatalog.validate(missingOwner, for: .controlHumanInput)
        }
        #expect(error?.message == "control.humanInput requires the parameter owner")
        let badOwner: JSONValue = ["session": "default", "owner": "a b"]
        #expect(throws: (any Error).self) { try badOwner.decode(ControlStatusParams.self) }
    }

    @Test func humanActionsRequireExactlyWhatTheyUse() throws {
        let valid: [HumanInputParams] = [
            Self.input(.click) { $0.target = .elementRef(1) },
            Self.input(.fill) { $0.target = .elementRef(1); $0.text = Redacted("") },
            Self.input(.type) { $0.target = .css("#otp"); $0.text = Redacted("123456") },
            Self.input(.press) { $0.key = "Enter" },
            Self.input(.press) { $0.key = "Enter"; $0.target = .elementRef(3); $0.tab = .first },
            Self.input(.navigate) { $0.url = try? PageURL(parsing: "https://example.test/") },
            Self.input(.back), Self.input(.forward), Self.input(.reload) { $0.tab = .first },
            Self.input(.tabSwitch) { $0.tab = .first }
        ]
        for params in valid {
            #expect(throws: Never.self) { try params.validated() }
        }
        let invalid: [(HumanInputParams, String)] = [
            (Self.input(.click), "the human action click requires target"),
            (Self.input(.fill) { $0.target = .elementRef(1) }, "the human action fill requires text"),
            (Self.input(.type) { $0.text = Redacted("x") }, "the human action type requires target"),
            (Self.input(.press), "the human action press requires key"),
            (Self.input(.navigate), "the human action navigate requires url"),
            (Self.input(.tabSwitch), "the human action tabSwitch requires tab"),
            (Self.input(.click) { $0.target = .elementRef(1); $0.text = Redacted("x") },
             "the human action click takes no text"),
            (Self.input(.back) { $0.key = "Enter" }, "the human action back takes no key"),
            (Self.input(.reload) { $0.target = .elementRef(1) }, "the human action reload takes no target")
        ]
        for (params, message) in invalid {
            let error = #expect(throws: ABError.self) { try params.validated() }
            #expect(error?.code == .invalidArguments)
            #expect(error?.message == message)
        }
    }

    /// The summary is the only form of a human action that is logged or broadcast.
    @Test func redactedSummariesNeverCarryTypedTextKeysSelectorsOrURLs() {
        let secret = "correct-horse-battery-staple"
        let fill = Self.input(.fill) { $0.target = .elementRef(2); $0.text = Redacted(secret) }
        #expect(fill.redactedSummary == "human typed 28 chars into @e2 [redacted]")
        let typed = Self.input(.type) { $0.target = .elementRef(2); $0.text = Redacted("한글🙂a") }
        #expect(typed.redactedSummary == "human typed 4 chars into @e2 [redacted]")
        let selector = Self.input(.fill) { params in
            params.target = try? ActionTarget(parsing: "text=\(secret)")
            params.text = Redacted(secret)
        }
        #expect(selector.redactedSummary == "human typed 28 chars into [selector] [redacted]")

        #expect(Self.input(.click) { $0.target = .elementRef(4) }.redactedSummary == "human clicked @e4")
        #expect(Self.input(.press) { $0.key = "Enter" }.redactedSummary == "human pressed Enter")
        // One character is typing: it is counted, not named. A combination is not named either.
        let character = Self.input(.press) { $0.key = "s"; $0.target = .elementRef(2) }
        #expect(character.redactedSummary == "human typed 1 chars into @e2 [redacted]")
        #expect(Self.input(.press) { $0.key = "Control+s" }.redactedSummary == "human pressed a key [redacted]")
        let navigate = Self.input(.navigate) { $0.url = try? PageURL(parsing: "https://bank.test/?token=\(secret)") }
        #expect(navigate.redactedSummary == "human navigated [redacted]")
        #expect(Self.input(.back).redactedSummary == "human went back")
        #expect(Self.input(.forward).redactedSummary == "human went forward")
        #expect(Self.input(.reload).redactedSummary == "human reloaded the page")
        #expect(Self.input(.tabSwitch) { $0.tab = .first }.redactedSummary == "human switched to t1")

        for params in [fill, selector, navigate, character] {
            #expect(!params.redactedSummary.contains(secret))
            #expect(!params.redactedSummary.contains("bank.test"))
        }
        // Printing the params prints no typed text either: it is `Redacted`.
        #expect(!String(describing: fill).contains(secret))
        #expect(String(describing: fill).contains("[REDACTED]"))
    }

    @Test func statusCarriesTheReasonAndNeverTheOwnerToken() throws {
        let person = try ControlOwner("tui-secret-token")
        let human = ControlStatusResult(
            session: .default, state: .humanControl(owner: person, preTakeoverURL: "https://pre.test/"),
            heldBy: person)
        #expect(human.state == .humanControl)
        #expect(human.held == true)
        let json = try #require(String(bytes: try JSONEncoder().encode(human), encoding: .utf8))
        #expect(!json.contains("tui-secret-token"))
        #expect(!json.contains("pre.test"))
        let asOther = ControlStatusResult(
            session: .default, state: .humanControl(owner: person, preTakeoverURL: ""), heldBy: .cli)
        #expect(asOther.held == false)
        #expect(ControlStatusResult(session: .default, state: .agentControl).held == nil)

        let gate = GateInfo(kind: .captcha, marker: "frame:recaptcha", tab: .first)
        let gated = ControlStatusResult(session: .default, state: .handoffRequested(.gateDetected(gate)))
        #expect(gated.reason == "gateDetected")
        #expect(gated.gate == gate)
        #expect(gated.reasonText == nil)
        let asked = ControlStatusResult(session: .default, state: .handoffRequested(.agentRequested("need 2FA")))
        #expect(asked.reason == "agentRequested")
        #expect(asked.reasonText == "need 2FA")
        #expect(try JSONValue(encoding: asked).decode(ControlStatusResult.self) == asked)
    }

    @Test func requestReasonsAreSingleLineAndBounded() {
        func normalized(_ reason: String?) -> String? {
            ControlRequestHumanParams(session: .default, reason: reason).normalizedReason()
        }
        #expect(normalized(nil) == nil)
        #expect(normalized("  \n\t ") == nil)
        #expect(normalized("need\n2FA \u{1B}[31mcode\r\n") == "need 2FA [31mcode")
        #expect(normalized(String(repeating: "x", count: 500))?.count == 200)
    }

    @Test func aReleasedEventEncodesOnlyWhetherTheURLChanged() throws {
        var event = SessionEvent(.controlReleased, session: .default)
        event.urlChanged = true
        let encoded = try JSONValue(encoding: event)
        guard case .object(let fields) = encoded else {
            Issue.record("an event must encode as an object")
            return
        }
        #expect(Set(fields.keys) == ["seq", "timestampMs", "session", "kind", "urlChanged"])
        #expect(encoded["kind"] == "control.released")
        #expect(try encoded.decode(SessionEvent.self) == event)
        #expect(try SessionEventKind.parseList("control.released,control.requested")
            == [.controlReleased, .controlRequested])
    }
}

/// The Level 2 pixel view on the wire: pointer actions of `control.humanInput` and `page.screencast`.
@Suite struct PixelProtocolTests {
    private static func pointer(_ action: HumanAction, _ change: (inout HumanInputParams) -> Void = { _ in })
    -> HumanInputParams {
        var params = HumanInputParams(session: .default, owner: .cli, action: action)
        change(&params)
        return params
    }

    @Test func pointerActionsNeedAPointInsideTheViewport() throws {
        let click = Self.pointer(.mouseClick) { $0.x = 12.5; $0.y = 0 }
        let wheel = Self.pointer(.mouseScroll) { $0.x = 640; $0.y = 360; $0.deltaY = -120 }
        for params in [click, wheel, Self.pointer(.mouseScroll) { $0.x = -1; $0.y = -1; $0.deltaY = 0 }] {
            #expect(throws: Never.self) { try params.validated() }
            let encoded = try JSONValue(encoding: params)
            try CommandCatalog.validate(encoded, for: .controlHumanInput)
            #expect(try encoded.decode(HumanInputParams.self) == params)
        }
        #expect(try JSONValue(encoding: click)["action"] == "mouseClick")
        #expect(try JSONValue(encoding: wheel)["deltaY"] == -120)

        let invalid: [(HumanInputParams, String)] = [
            (Self.pointer(.mouseClick), "the human action mouseClick requires x"),
            (Self.pointer(.mouseClick) { $0.x = 1 }, "the human action mouseClick requires y"),
            (Self.pointer(.mouseScroll) { $0.x = 1; $0.y = 1 }, "the human action mouseScroll requires deltaY"),
            (Self.pointer(.mouseClick) { $0.x = 1; $0.y = 1; $0.deltaY = 1 },
             "the human action mouseClick takes no deltaY"),
            (Self.pointer(.mouseClick) { $0.x = 1; $0.y = 1; $0.target = .elementRef(1) },
             "the human action mouseClick takes no target"),
            (Self.pointer(.click) { $0.target = .elementRef(1); $0.x = 1 }, "the human action click takes no x"),
            (Self.pointer(.mouseClick) { $0.x = -0.5; $0.y = 1 }, "the human action mouseClick needs x of 0 or more"),
            (Self.pointer(.mouseClick) { $0.x = 1; $0.y = -1 }, "the human action mouseClick needs y of 0 or more"),
            (Self.pointer(.mouseClick) { $0.x = .infinity; $0.y = 1 }, "the human action mouseClick needs a finite x"),
            (Self.pointer(.mouseScroll) { $0.x = 1; $0.y = .nan; $0.deltaY = 1 },
             "the human action mouseScroll needs a finite y"),
            (Self.pointer(.mouseScroll) { $0.x = 1; $0.y = 1; $0.deltaY = -.infinity },
             "the human action mouseScroll needs a finite deltaY")
        ]
        for (params, message) in invalid {
            let error = #expect(throws: ABError.self) { try params.validated() }
            #expect(error?.code == .invalidArguments)
            #expect(error?.message == message)
        }
    }

    /// A point of the viewport can sit on anything, so the summary names no place.
    @Test func pointerSummariesNameNoPlace() {
        let click = Self.pointer(.mouseClick) { $0.x = 417; $0.y = 233 }
        let wheel = Self.pointer(.mouseScroll) { $0.x = 417; $0.y = 233; $0.deltaY = 960 }
        #expect(click.redactedSummary == "human clicked viewport")
        #expect(wheel.redactedSummary == "human scrolled viewport")
        for summary in [click.redactedSummary, wheel.redactedSummary] {
            #expect(!summary.contains("417") && !summary.contains("233") && !summary.contains("960"))
        }
        // The first eleven actions keep their order and wire names; the newer ones follow them.
        #expect(HumanAction.allCases.count == 20)
        #expect(HumanAction.allCases.prefix(11).map(\.rawValue) == [
            "click", "fill", "type", "press", "navigate", "back", "forward", "reload", "tabSwitch", "mouseClick",
            "mouseScroll"
        ])
        #expect(HumanAction.allCases.suffix(9).map(\.rawValue) == [
            "select", "insertText", "mouseMove", "mouseDrag", "tabNew", "tabClose", "mouseDown", "mouseDragMove",
            "mouseUp"
        ])
    }

    @Test func screencastParamsMatchTheCatalogAndCheckTheirRanges() throws {
        let descriptor = CommandCatalog.descriptor(for: .pageScreencast)
        #expect(RPCMethod.pageScreencast.rawValue == "page.screencast")
        #expect(!descriptor.isMutating)
        #expect(descriptor.parameters.map(\.name) == ["session", "action", "tab", "maxWidth", "maxHeight", "quality"])
        #expect(ScreencastAction.allCases.map(\.rawValue) == ["start", "stop", "frame"])

        var start = ScreencastParams(session: .default, action: .start, tab: .first)
        start.maxWidth = 1200
        start.maxHeight = 16
        start.quality = 100
        for params in [start, ScreencastParams(session: .default, action: .frame),
                       ScreencastParams(session: .default, action: .stop, tab: .first)] {
            #expect(throws: Never.self) { try params.validated() }
            let encoded = try JSONValue(encoding: params)
            try CommandCatalog.validate(encoded, for: .pageScreencast)
            #expect(try encoded.decode(ScreencastParams.self) == params)
        }

        var hinted = ScreencastParams(session: .default, action: .frame)
        hinted.maxWidth = 800
        var narrow = start
        narrow.maxWidth = 15
        var tall = start
        tall.maxHeight = 4097
        var dull = start
        dull.quality = 0
        let invalid: [(ScreencastParams, String)] = [
            (hinted, "the screencast action frame takes no maxWidth"),
            (narrow, "maxWidth must be between 16 and 4096"),
            (tall, "maxHeight must be between 16 and 4096"),
            (dull, "quality must be between 1 and 100")
        ]
        for (params, message) in invalid {
            let error = #expect(throws: ABError.self) { try params.validated() }
            #expect(error?.code == .invalidArguments)
            #expect(error?.message == message)
        }
        let unknown: JSONValue = ["session": "default", "action": "rewind"]
        #expect(throws: (any Error).self) { try unknown.decode(ScreencastParams.self) }
    }

    @Test func aScreencastResultCarriesAFrameOnlyWhenThereIsOne() throws {
        let idle = ScreencastResult(tab: .first, active: false, sequence: 0)
        let encodedIdle = try JSONValue(encoding: idle)
        #expect(encodedIdle == ["tab": "t1", "active": false, "sequence": 0])

        var frame = ScreencastResult(tab: .first, active: true, sequence: 7)
        frame.imageBase64 = "iVBORw0KGgo="
        frame.pixelWidth = 800
        frame.pixelHeight = 600
        frame.viewportWidth = 1280
        frame.viewportHeight = 960
        let encoded = try JSONValue(encoding: frame)
        #expect(encoded["imageBase64"] == "iVBORw0KGgo=")
        #expect(encoded["pixelWidth"] == 800 && encoded["viewportHeight"] == 960)
        #expect(try encoded.decode(ScreencastResult.self) == frame)
    }
}
