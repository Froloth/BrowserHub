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
    @Test func paramsOfTheTypedRequestsAreAccepted() throws {
        try CommandCatalog.validate(
            try JSONValue(encoding: HelloParams(protocolVersion: ProtocolVersion.current, clientBuild: "b")), for: .hello)
        try CommandCatalog.validate(try JSONValue(encoding: SessionParams(session: .default)), for: .sessionOpen)
        try CommandCatalog.validate(try JSONValue(encoding: SessionParams(session: .default)), for: .sessionClose)
        for method in [RPCMethod.daemonStatus, .daemonStop, .sessionList] {
            try CommandCatalog.validate(nil, for: method)
            try CommandCatalog.validate(.null, for: method)
            try CommandCatalog.validate([:], for: method)
        }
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
            try JSONValue(encoding: PageFillParams(session: .default, target: .css("#pw"), value: "x")),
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
            try JSONValue(encoding: PageGetParams(session: .default, property: .attr, target: .elementRef(1), attribute: "href")),
            for: .pageGet)
        for method in [RPCMethod.pageBack, .pageForward, .pageReload] {
            try CommandCatalog.validate(
                try JSONValue(encoding: PageHistoryParams(session: .default, timeoutMs: 2000)),
                for: method)
        }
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

    @Test func mutatingFlagsMatchCommandSemantics() {
        let nonMutating: Set<RPCMethod> = [
            .hello, .daemonStatus, .sessionList, .pageSnapshot, .pageWait, .pageScreenshot, .pageGet, .tabList,
        ]
        for descriptor in CommandCatalog.all {
            #expect(descriptor.isMutating == !nonMutating.contains(descriptor.method))
        }
    }

    private static let wrongShapes: [(RPCMethod, JSONValue, String)] = [
        (.sessionOpen, .null, "session.open requires the parameter session"),
        (.sessionOpen, .object([:]), "session.open requires the parameter session"),
        (.sessionOpen, ["session": nil], "session.open requires the parameter session"),
        (.sessionOpen, ["session": 7], "the parameter session of session.open must be a string"),
        (.sessionOpen, ["session": "a", "sesion": "b"], "session.open has no parameter named sesion"),
        (.sessionOpen, .array(["default"]), "params of session.open must be an object"),
        (.sessionList, ["session": "a"], "session.list has no parameter named session"),
        (.hello, ["protocolVersion": "1", "clientBuild": "b"], "the parameter protocolVersion of hello must be a whole number"),
        (.hello, ["protocolVersion": 1.5, "clientBuild": "b"], "the parameter protocolVersion of hello must be a whole number"),
        (.hello, ["protocolVersion": 1], "hello requires the parameter clientBuild"),
        (.pageClick, ["session": "default", "target": "@e1", "doubleClick": "yes"],
            "the parameter doubleClick of page.click must be a boolean"),
        (.pageOpen, ["session": "default"], "page.open requires the parameter url"),
    ]

    @Test(arguments: wrongShapes)
    func wrongShapesAreInvalidArguments(method: RPCMethod, params: JSONValue, message: String) {
        let error = #expect(throws: ABError.self) { try CommandCatalog.validate(params, for: method) }
        #expect(error?.code == .invalidArguments)
        #expect(error?.message == message)
    }
}
