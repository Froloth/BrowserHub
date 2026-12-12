import ABCore
import ABProtocol
import Testing

@Suite struct CommandCatalogTests {
    @Test func everyMethodIsDescribedOnce() {
        #expect(CommandCatalog.all.map(\.method) == RPCMethod.allCases)
        for descriptor in CommandCatalog.all {
            #expect(!descriptor.summary.isEmpty, "\(descriptor.method.rawValue) has no summary")
            #expect(descriptor.summary.hasSuffix("."))
            #expect(Set(descriptor.parameters.map(\.name)).count == descriptor.parameters.count)
        }
    }

    /// The params the client really sends must pass the catalog's check.
    @Test func paramsOfTheTypedDaemonAndSessionRequestsAreAccepted() throws {
        try CommandCatalog.validate(
            try JSONValue(encoding: HelloParams(protocolVersion: ProtocolVersion.current, clientBuild: "b")),
            for: .hello)
        try CommandCatalog.validate(try JSONValue(encoding: SessionParams(session: .default)), for: .sessionOpen)
        try CommandCatalog.validate(try JSONValue(encoding: SessionParams(session: .default)), for: .sessionClose)
        for method in [RPCMethod.daemonStatus, .daemonStop, .sessionList] {
            try CommandCatalog.validate(nil, for: method)
            try CommandCatalog.validate(.null, for: method)
            try CommandCatalog.validate([:], for: method)
        }
    }

    @Test func paramsOfTheTypedPageRequestsAreAccepted() throws {
        try CommandCatalog.validate(
            try JSONValue(encoding: PageOpenParams(session: .default, url: try PageURL(parsing: "https://example.test"))),
            for: .pageOpen)
        try CommandCatalog.validate(
            try JSONValue(encoding: PageSnapshotParams(session: .default, tab: .first, mode: .interactive)),
            for: .pageSnapshot)
        try CommandCatalog.validate(
            try JSONValue(encoding: PageClickParams(
                session: .default, target: .elementRef(1), button: .left, doubleClick: true, expectedGeneration: 2,
                includeSnapshot: true, timeoutMs: 1000)),
            for: .pageClick)
        try CommandCatalog.validate(
            try JSONValue(encoding: PageFillParams(session: .default, target: .css("#pw"), value: Redacted("x"))),
            for: .pageFill)
        try CommandCatalog.validate(
            try JSONValue(encoding: PageTypeParams(session: .default, target: .elementRef(1), text: "abc")),
            for: .pageType)
        try CommandCatalog.validate(
            try JSONValue(encoding: PagePressParams(session: .default, key: "Enter", target: nil)),
            for: .pagePress)
        try CommandCatalog.validate(
            try JSONValue(encoding: PageWaitParams(session: .default, text: "Ready", load: true, timeoutMs: 500)),
            for: .pageWait)
        try CommandCatalog.validate(
            try JSONValue(encoding: PageEvalParams(session: .default, expression: "1 + 1")),
            for: .pageEval)
        try CommandCatalog.validate(
            try JSONValue(encoding: PageScreenshotParams(session: .default, fullPage: true, inline: false)),
            for: .pageScreenshot)
        try CommandCatalog.validate(
            try JSONValue(
                encoding: PageGetParams(session: .default, property: .attr, target: .elementRef(1), attribute: "href")),
            for: .pageGet)
        for method in [RPCMethod.pageBack, .pageForward, .pageReload] {
            try CommandCatalog.validate(
                try JSONValue(encoding: PageHistoryParams(session: .default, timeoutMs: 2000)),
                for: method)
        }
    }

    @Test func paramsOfTheTypedTabRequestsAreAccepted() throws {
        try CommandCatalog.validate(
            try JSONValue(encoding: TabListParams(session: .default)),
            for: .tabList)
        try CommandCatalog.validate(
            try JSONValue(encoding: TabNewParams(
                session: .default, url: try PageURL(parsing: "https://example.test"), timeoutMs: 5000)),
            for: .tabNew)
        try CommandCatalog.validate(
            try JSONValue(encoding: TabSwitchParams(session: .default, tab: .first)),
            for: .tabSwitch)
        try CommandCatalog.validate(
            try JSONValue(encoding: TabCloseParams(session: .default, tab: try TabID(number: 2))),
            for: .tabClose)
    }

    @Test func snapshotBudgetParamsAreDescribedAndAccepted() throws {
        let names = CommandCatalog.descriptor(for: .pageSnapshot).parameters.map(\.name)
        #expect(names == ["session", "tab", "mode", "scope", "depth", "viewport", "diff", "maxTokens"])
        let params = PageSnapshotParams(
            session: .default, tab: .first, mode: .full, scope: .frame(1), depth: 2, viewport: true, diff: nil,
            maxTokens: 500)
        let encoded = try JSONValue(encoding: params)
        try CommandCatalog.validate(encoded, for: .pageSnapshot)
        #expect(encoded["scope"] == "@f1")
        #expect(try encoded.decode(PageSnapshotParams.self) == params)
        #expect(throws: Never.self) { try params.validated() }

        let invalid = [
            PageSnapshotParams(session: .default, mode: .text, diff: true),
            PageSnapshotParams(session: .default, scope: .element(1), diff: true),
            PageSnapshotParams(session: .default, depth: 0),
            PageSnapshotParams(session: .default, maxTokens: 0)
        ]
        for rejected in invalid {
            let error = #expect(throws: ABError.self) { try rejected.validated() }
            #expect(error?.code == .invalidArguments)
        }
        let badScope: JSONValue = ["session": "default", "scope": "e1"]
        #expect(throws: (any Error).self) { try badScope.decode(PageSnapshotParams.self) }
    }

    @Test func targetParametersNameEverySelectorForm() {
        let methods: [RPCMethod] = [.pageClick, .pageFill, .pageType, .pagePress, .pageWait, .pageGet]
        for method in methods {
            let target = CommandCatalog.descriptor(for: method).parameters.first { $0.name == "target" }
            #expect(target?.summary.contains("text=<text>") == true, "\(method.rawValue)")
            #expect(target?.summary.contains("role=<role>") == true, "\(method.rawValue)")
        }
        #expect(CommandCatalog.descriptor(for: .pageSnapshot).parameters.first { $0.name == "mode" }?.summary
            == "Snapshot mode: interactive, full, or text.")
    }

    @Test func mutatingFlagsMatchCommandSemantics() {
        let nonMutating: Set<RPCMethod> = [
            .hello, .daemonStatus, .sessionList, .pageSnapshot, .pageWait, .pageScreenshot, .pageGet, .tabList,
            .dialogStatus, .cookieList, .storageList, .storageGet, .downloadList, .pagePDF, .networkList, .consoleList,
            .routeList, .eventsList, .eventsSubscribe, .controlStatus, .controlWaitHumanDone,
            .pageScreencast, .networkHar, .recordStatus
        ]
        for descriptor in CommandCatalog.all {
            #expect(descriptor.isMutating == !nonMutating.contains(descriptor.method))
        }
    }

    /// Params of the wrong shape and the message the catalog must give for them.
    struct WrongShape: Sendable, CustomTestStringConvertible {
        var method: RPCMethod
        var params: JSONValue
        var message: String

        init(_ method: RPCMethod, _ params: JSONValue, _ message: String) {
            self.method = method
            self.params = params
            self.message = message
        }

        var testDescription: String { "\(method.rawValue): \(message)" }
    }

    private static let wholeNumberMessage = "the parameter protocolVersion of hello must be a whole number"

    private static let wrongShapes: [WrongShape] = [
        WrongShape(.sessionOpen, .null, "session.open requires the parameter session"),
        WrongShape(.sessionOpen, .object([:]), "session.open requires the parameter session"),
        WrongShape(.sessionOpen, ["session": nil], "session.open requires the parameter session"),
        WrongShape(.sessionOpen, ["session": 7], "the parameter session of session.open must be a string"),
        WrongShape(.sessionOpen, ["session": "a", "sesion": "b"], "session.open has no parameter named sesion"),
        WrongShape(.sessionOpen, .array(["default"]), "params of session.open must be an object"),
        WrongShape(.sessionList, ["session": "a"], "session.list has no parameter named session"),
        WrongShape(.hello, ["protocolVersion": "1", "clientBuild": "b"], wholeNumberMessage),
        WrongShape(.hello, ["protocolVersion": 1.5, "clientBuild": "b"], wholeNumberMessage),
        WrongShape(.hello, ["protocolVersion": 1], "hello requires the parameter clientBuild"),
        WrongShape(
            .pageClick, ["session": "default", "target": "@e1", "doubleClick": "yes"],
            "the parameter doubleClick of page.click must be a boolean"),
        WrongShape(.pageOpen, ["session": "default"], "page.open requires the parameter url"),
        WrongShape(
            .pageSnapshot, ["session": "default", "depth": "1"],
            "the parameter depth of page.snapshot must be a whole number"),
        WrongShape(
            .pageSnapshot, ["session": "default", "viewport": 1],
            "the parameter viewport of page.snapshot must be a boolean")
    ]

    @Test(arguments: wrongShapes)
    func wrongShapesAreInvalidArguments(shape: WrongShape) {
        let error = #expect(throws: ABError.self) { try CommandCatalog.validate(shape.params, for: shape.method) }
        #expect(error?.code == .invalidArguments)
        #expect(error?.message == shape.message)
    }
}
