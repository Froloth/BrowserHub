import ABCore
import ABProtocol
import Foundation
import Testing

/// `page.hover`, `page.select`, `page.drag` and `page.scroll` on the wire, the wider `control.humanInput`,
/// and the recording fields that let a replay find an element again.
@Suite struct AdvancedActionProtocolTests {
    private static let advanced: [RPCMethod] = [.pageHover, .pageSelect, .pageDrag, .pageScroll]

    /// Params the catalog refuses, and the message it refuses them with.
    private struct WrongShape {
        var method: RPCMethod
        var params: JSONValue
        var message: String

        init(_ method: RPCMethod, _ params: JSONValue, _ message: String) {
            self.method = method
            self.params = params
            self.message = message
        }
    }

    private static func human(_ action: HumanAction, _ change: (inout HumanInputParams) -> Void = { _ in })
    -> HumanInputParams {
        var params = HumanInputParams(session: .default, owner: .cli, action: action)
        change(&params)
        return params
    }

    @Test func theNewMethodsCloseTheListAndBelongToEveryFamilyOfActions() {
        #expect(Self.advanced.map(\.rawValue) == ["page.hover", "page.select", "page.drag", "page.scroll"])
        // Methods are only appended: `console.capture` came after the four actions.
        #expect(Array(RPCMethod.allCases.suffix(5).prefix(4)) == Self.advanced)
        #expect(RPCMethod.allCases.last == .consoleCapture)
        for method in Self.advanced {
            let descriptor = CommandCatalog.descriptor(for: method)
            #expect(descriptor.method == method)
            #expect(descriptor.isMutating, "\(method.rawValue)")
            #expect(CommandCatalog.pageActingMethods.contains(method), "\(method.rawValue)")
            #expect(!CommandCatalog.leaseExemptMethods.contains(method), "\(method.rawValue)")
            let closing = descriptor.parameters.suffix(3).map(\.name)
            #expect(closing == ["expectedGeneration", "includeSnapshot", "timeoutMs"])
        }
        #expect(
            CommandCatalog.descriptor(for: .pageSelect).parameters.filter(\.isRequired).map(\.name) == [
                "session", "target", "values"
            ])
        #expect(
            CommandCatalog.descriptor(for: .pageDrag).parameters.filter(\.isRequired).map(\.name) == [
                "session", "source", "destination"
            ])
        #expect(CommandCatalog.descriptor(for: .pageScroll).parameters.filter(\.isRequired).map(\.name) == ["session"])
    }

    @Test func paramsRoundTripAndMatchTheCatalog() throws {
        let hover = PageHoverParams(session: .default, tab: .first, target: .css("#menu"), timeoutMs: 2000)
        let select = PageSelectParams(
            session: .default, target: .elementRef(2), values: ["g", "Sunny"], expectedGeneration: 4)
        let drag = PageDragParams(
            session: .default, source: .elementRef(1), destination: .css("#slot"), includeSnapshot: true)
        var scroll = PageScrollParams(session: .default, tab: .first)
        scroll.x = 10
        scroll.y = 20.5
        scroll.deltaX = -3
        scroll.deltaY = 250

        let encodedHover = try JSONValue(encoding: hover)
        try CommandCatalog.validate(encodedHover, for: .pageHover)
        #expect(try encodedHover.decode(PageHoverParams.self) == hover)
        let encodedSelect = try JSONValue(encoding: select)
        try CommandCatalog.validate(encodedSelect, for: .pageSelect)
        #expect(encodedSelect["values"] == ["g", "Sunny"])
        #expect(try encodedSelect.decode(PageSelectParams.self) == select)
        let encodedDrag = try JSONValue(encoding: drag)
        try CommandCatalog.validate(encodedDrag, for: .pageDrag)
        #expect(encodedDrag["source"] == "@e1" && encodedDrag["destination"] == "css=#slot")
        #expect(try encodedDrag.decode(PageDragParams.self) == drag)
        let encodedScroll = try JSONValue(encoding: scroll)
        try CommandCatalog.validate(encodedScroll, for: .pageScroll)
        #expect(try encodedScroll.decode(PageScrollParams.self) == scroll)
        #expect(try scroll.scrollRequest().point == ViewportPoint(x: 10, y: 20.5))
        // A scroll that names nothing is a valid call: 400 pixels down at the centre of the viewport.
        let bare = PageScrollParams(session: .default)
        try CommandCatalog.validate(try JSONValue(encoding: bare), for: .pageScroll)
        #expect(try bare.scrollRequest().deltaY == 400)
    }

    private static let wrongShapes: [WrongShape] = [
        WrongShape(.pageHover, ["session": "default"], "page.hover requires the parameter target"),
        WrongShape(
            .pageSelect, ["session": "default", "target": "@e1"], "page.select requires the parameter values"),
        WrongShape(
            .pageSelect, ["session": "default", "target": "@e1", "values": "r"],
            "the parameter values of page.select must be a list of strings"),
        WrongShape(
            .pageDrag, ["session": "default", "source": "@e1"], "page.drag requires the parameter destination"),
        WrongShape(
            .pageDrag, ["session": "default", "destination": "@e1"], "page.drag requires the parameter source"),
        WrongShape(
            .pageDrag, ["session": "default", "source": "@e1", "destination": "@e2", "target": "@e3"],
            "page.drag has no parameter named target"),
        WrongShape(
            .pageScroll, ["session": "default", "deltaY": "400"],
            "the parameter deltaY of page.scroll must be a number"),
        WrongShape(.pageScroll, ["session": "default", "dy": 400], "page.scroll has no parameter named dy")
    ]

    @Test func wrongShapesAreRefusedBeforeAnythingRuns() {
        for shape in Self.wrongShapes {
            let error = #expect(throws: ABError.self, "\(shape.message)") {
                try CommandCatalog.validate(shape.params, for: shape.method)
            }
            #expect(error?.code == .invalidArguments)
            #expect(error?.message == shape.message)
        }
        let empty = PageSelectParams(session: .default, target: .elementRef(1), values: [])
        #expect(#expect(throws: ABError.self) { try empty.validated() }?.message == "select needs at least one value")
        var both = PageScrollParams(session: .default, target: .elementRef(1))
        both.x = 1
        both.y = 1
        #expect(
            #expect(throws: ABError.self) { try both.scrollRequest() }?.message
                == "scroll takes a target or a point, not both")
    }

    // MARK: - control.humanInput

    @Test func theNewHumanActionsValidateRoundTripAndMatchTheCatalog() throws {
        let valid: [HumanInputParams] = [
            Self.human(.select) { $0.target = .elementRef(2); $0.values = ["g"] },
            Self.human(.insertText) { $0.text = Redacted("안녕 hello") },
            Self.human(.mouseMove) { $0.x = 0; $0.y = 12.5 },
            Self.human(.mouseDrag) { $0.x = 10; $0.y = 20; $0.toX = 300; $0.toY = 0 },
            Self.human(.mouseClick) { $0.x = 4; $0.y = 5; $0.button = .right },
            Self.human(.mouseClick) { $0.x = 4; $0.y = 5; $0.button = .left; $0.clickCount = 2 },
            Self.human(.mouseClick) { $0.x = 4; $0.y = 5; $0.clickCount = 1 }
        ]
        for params in valid {
            #expect(throws: Never.self, "\(params.action.rawValue)") { try params.validated() }
            let encoded = try JSONValue(encoding: params)
            try CommandCatalog.validate(encoded, for: .controlHumanInput)
            #expect(try encoded.decode(HumanInputParams.self) == params)
        }
        #expect(try JSONValue(encoding: valid[4])["button"] == "right")
        #expect(try JSONValue(encoding: valid[5])["clickCount"] == 2)
        // The five new parameters follow every older one, so no older position changed.
        let names = CommandCatalog.descriptor(for: .controlHumanInput).parameters.map(\.name)
        #expect(names.suffix(5) == ["values", "button", "clickCount", "toX", "toY"])
        #expect(CommandCatalog.descriptor(for: .controlHumanInput).parameters.suffix(5).allSatisfy { !$0.isRequired })
    }

    private static func expectRefused(_ invalid: [(HumanInputParams, String)]) {
        for (params, message) in invalid {
            let error = #expect(throws: ABError.self, "\(message)") { try params.validated() }
            #expect(error?.code == .invalidArguments)
            #expect(error?.message == message)
        }
    }

    @Test func selectInsertTextAndMoveRefuseWhatBelongsToAnotherAction() {
        Self.expectRefused([
            (Self.human(.select) { $0.target = .elementRef(1) }, "the human action select requires values"),
            (Self.human(.select) { $0.values = ["a"] }, "the human action select requires target"),
            (
                Self.human(.select) { $0.target = .elementRef(1); $0.values = [] },
                "the human action select needs at least one value"
            ),
            (Self.human(.insertText), "the human action insertText requires text"),
            (
                Self.human(.insertText) { $0.text = Redacted("a"); $0.target = .elementRef(1) },
                "the human action insertText takes no target"
            ),
            (Self.human(.mouseMove) { $0.x = 1 }, "the human action mouseMove requires y"),
            (Self.human(.mouseMove) { $0.x = -1; $0.y = 1 }, "the human action mouseMove needs x of 0 or more"),
            (
                Self.human(.mouseMove) { $0.x = 1; $0.y = 1; $0.button = .left },
                "the human action mouseMove takes no button"
            )
        ])
    }

    @Test func dragsAndClicksRefuseBadPointsCountsAndForeignFields() {
        Self.expectRefused([
            (Self.human(.mouseDrag) { $0.x = 1; $0.y = 1; $0.toX = 2 }, "the human action mouseDrag requires toY"),
            (
                Self.human(.mouseDrag) { $0.x = 1; $0.y = 1; $0.toX = 2; $0.toY = -3 },
                "the human action mouseDrag needs toY of 0 or more"
            ),
            (
                Self.human(.mouseDrag) { $0.x = 1; $0.y = 1; $0.toX = .infinity; $0.toY = 3 },
                "the human action mouseDrag needs a finite toX"
            ),
            (
                Self.human(.mouseClick) { $0.x = 1; $0.y = 1; $0.clickCount = 3 },
                "the human action mouseClick needs a clickCount of 1 or 2"
            ),
            (
                Self.human(.mouseClick) { $0.x = 1; $0.y = 1; $0.clickCount = 0 },
                "the human action mouseClick needs a clickCount of 1 or 2"
            ),
            (
                Self.human(.mouseScroll) { $0.x = 1; $0.y = 1; $0.deltaY = 1; $0.clickCount = 2 },
                "the human action mouseScroll takes no clickCount"
            ),
            (
                Self.human(.click) { $0.target = .elementRef(1); $0.button = .right },
                "the human action click takes no button"
            ),
            (Self.human(.mouseClick) { $0.x = 1; $0.y = 1; $0.toX = 2 }, "the human action mouseClick takes no toX"),
            (
                Self.human(.fill) { $0.target = .elementRef(1); $0.text = Redacted("a"); $0.values = ["a"] },
                "the human action fill takes no values"
            )
        ])
    }

    /// The summary is all a log, an event or an error ever holds of a human action.
    @Test func theNewSummariesCarryNoTextValueSelectorOrCoordinate() {
        let secret = "correct-horse-battery-staple"
        let select = Self.human(.select) { $0.target = .elementRef(7); $0.values = [secret, "visa-4242"] }
        let selectBySelector = Self.human(.select) { $0.target = .css("#card-\(secret)"); $0.values = [secret] }
        let insert = Self.human(.insertText) { $0.text = Redacted(secret) }
        let move = Self.human(.mouseMove) { $0.x = 417; $0.y = 233 }
        let drag = Self.human(.mouseDrag) { $0.x = 417; $0.y = 233; $0.toX = 911; $0.toY = 655 }
        let rightClick = Self.human(.mouseClick) { $0.x = 417; $0.y = 233; $0.button = .right; $0.clickCount = 2 }
        #expect(select.redactedSummary == "human selected option in @e7 [redacted]")
        #expect(selectBySelector.redactedSummary == "human selected option in [selector] [redacted]")
        #expect(insert.redactedSummary == "human typed 28 chars into the page [redacted]")
        #expect(move.redactedSummary == "human moved pointer")
        #expect(drag.redactedSummary == "human dragged viewport")
        #expect(rightClick.redactedSummary == "human clicked viewport")
        for params in [select, selectBySelector, insert, move, drag, rightClick] {
            let summary = params.redactedSummary
            for hidden in [secret, "visa-4242", "417", "233", "911", "655", "right"] {
                #expect(!summary.contains(hidden), "\(params.action.rawValue) leaked \(hidden)")
            }
        }
        // The text is redacted in a dump of the params too.
        #expect(!"\(insert)".contains(secret))
    }

    // MARK: - Recordings

    @Test func recordedStepsKeepTheNewFieldsAndOlderRecordingsStillDecode() throws {
        var drag = RecordedStep(method: .pageDrag, tab: .first)
        drag.target = .elementRef(3)
        drag.fallbackTargets = [.css(#"[data-testid="card-a"]"#), try ActionTarget(parsing: "text=Card A")]
        drag.destination = .elementRef(9)
        drag.destinationFallbacks = [.css("#done")]
        var select = RecordedStep(method: .pageSelect)
        select.target = .css("#color")
        select.values = ["g", "Sunny"]
        var scroll = RecordedStep(method: .pageScroll)
        scroll.x = 10
        scroll.y = 20
        scroll.deltaX = 0
        scroll.deltaY = -150.5
        var hover = RecordedStep(method: .pageHover)
        hover.target = .elementRef(1)
        let recording = ActionRecording(steps: [hover, select, drag, scroll])
        let bytes = try JSONCoding.encode(recording)
        #expect(try ActionRecording.decode(bytes) == recording)
        let text = String(bytes: bytes, encoding: .utf8) ?? ""
        #expect(text.contains(#""fallbackTargets":["css=[data-testid=\"card-a\"]","text=Card A"]"#))
        #expect(text.contains(#""destinationFallbacks":["css=#done"]"#))
        // A step without the new fields writes none of them, so older readers see the shape they know.
        let plain = String(bytes: try JSONCoding.encode(hover), encoding: .utf8) ?? ""
        #expect(plain == #"{"method":"page.hover","target":"@e1"}"#)

        let old = #"{"version":1,"steps":[{"method":"page.click","target":"@e2","button":"left"}]}"#
        let decoded = try ActionRecording.decode(Array(old.utf8))
        #expect(decoded.steps.first?.target == .elementRef(2))
        #expect(decoded.steps.first?.fallbackTargets == nil && decoded.steps.first?.destination == nil)
        // A fallback that is not a target makes the whole recording invalid: nothing is guessed.
        let bad = #"{"version":1,"steps":[{"method":"page.click","target":"@e2","fallbackTargets":["bare"]}]}"#
        #expect(throws: ABError.self) { try ActionRecording.decode(Array(bad.utf8)) }
    }
}
