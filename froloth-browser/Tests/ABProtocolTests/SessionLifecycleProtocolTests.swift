import ABCore
import ABProtocol
import Testing

@Suite struct SessionLifecycleProtocolTests {
    @Test func modeParamsAndResultsRoundTrip() throws {
        let params = SessionModeParams(session: try SessionID("work"), headless: false)
        let decoded = try JSONValue(encoding: params).decode(SessionModeParams.self)
        #expect(decoded == params)
        #expect(try JSONValue(encoding: SessionModeParams(session: .default))["headless"] == nil)

        let info = SessionInfo(
            id: .default, state: .running, profile: nil,
            browser: BrowserInfo(product: "Chrome/1", protocolVersion: "1.3", pid: 42, headless: true), policy: nil)
        let result = SessionRestoreResult(
            session: info, restored: true,
            tabs: [TabInfo(id: .first, url: "https://example.test/", title: "", active: true)],
            cookies: 3, skipped: ["file:///x"])
        #expect(try JSONValue(encoding: result).decode(SessionRestoreResult.self) == result)
    }

    @Test func catalogDescribesTheModeParameter() throws {
        for method in [RPCMethod.sessionOpen, .sessionResume, .sessionRelaunch] {
            let descriptor = CommandCatalog.descriptor(for: method)
            #expect(descriptor.method == method)
            #expect(descriptor.isMutating)
            #expect(descriptor.parameters.contains { $0.name == "headless" && !$0.isRequired })
        }
        #expect(RPCMethod.sessionResume.rawValue == "session.resume")
        #expect(RPCMethod.sessionRelaunch.rawValue == "session.relaunch")

        let valid: JSONValue = ["session": "work", "headless": false]
        try CommandCatalog.validate(valid, for: .sessionResume)
        try CommandCatalog.validate(["session": "work"], for: .sessionRelaunch)
        let wrongType = #expect(throws: ABError.self) {
            try CommandCatalog.validate(["session": "work", "headless": "no"], for: .sessionRelaunch)
        }
        #expect(wrongType?.code == .invalidArguments)
        let openParams = try JSONValue(encoding: SessionOpenParams(session: .default, headless: false))
        try CommandCatalog.validate(openParams, for: .sessionOpen)
        #expect(openParams["headless"] == .bool(false))
    }
}
