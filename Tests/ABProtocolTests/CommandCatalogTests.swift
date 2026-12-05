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
    ]

    @Test(arguments: wrongShapes)
    func wrongShapesAreInvalidArguments(method: RPCMethod, params: JSONValue, message: String) {
        let error = #expect(throws: ABError.self) { try CommandCatalog.validate(params, for: method) }
        #expect(error?.code == .invalidArguments)
        #expect(error?.message == message)
    }
}
