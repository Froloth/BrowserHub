import ABCore
import ABProtocol
import Testing

@Suite struct DialogAndPolicyProtocolTests {
    @Test func dialogAndPolicyParamsPassTheCatalogCheck() throws {
        let policy = PolicyConfig(allowDomains: ["example.test"], denyDomains: ["*.ads.test"], allowEval: false)
        let open = try JSONValue(encoding: SessionOpenParams(session: .default, policy: policy))
        try CommandCatalog.validate(open, for: .sessionOpen)
        #expect(open["allowDomains"] == ["example.test"])
        #expect(open["allowEval"] == .bool(false))
        #expect(try open.decode(SessionOpenParams.self).policy == policy)

        let permissive = try JSONValue(encoding: SessionOpenParams(session: .default))
        #expect(permissive["allowDomains"] == nil)
        #expect(permissive["allowEval"] == nil)
        #expect(try permissive.decode(SessionOpenParams.self).policy.isPermissive)

        try CommandCatalog.validate(
            try JSONValue(encoding: DialogParams(session: .default, tab: .first)), for: .dialogStatus)
        try CommandCatalog.validate(try JSONValue(encoding: DialogParams(session: .default)), for: .dialogDismiss)
        try CommandCatalog.validate(
            try JSONValue(encoding: DialogAcceptParams(session: .default, text: "Ada", timeoutMs: 500)),
            for: .dialogAccept)
    }

    @Test func listParamsMustHoldOnlyStrings() {
        let error = #expect(throws: ABError.self) {
            try CommandCatalog.validate(["session": "s", "allowDomains": ["a.test", 1]], for: .sessionOpen)
        }
        #expect(error?.code == .invalidArguments)
    }

    @Test func fillValuesTravelAsPlainStringsButPrintRedacted() throws {
        let params = PageFillParams(session: .default, target: .css("#pw"), value: Redacted("hunter2"))
        let encoded = try JSONValue(encoding: params)
        #expect(encoded["value"] == .string("hunter2"))
        #expect(try encoded.decode(PageFillParams.self).value.expose() == "hunter2")
        #expect(!String(describing: params).contains("hunter2"))
        #expect(!String(reflecting: params).contains("hunter2"))
    }

    @Test func resultsCarryADialogOnlyWhenOneIsOpen() throws {
        let plain = try JSONValue(encoding: ActionResult(
            tab: "t1", url: "about:blank", generation: 1, navigated: false, domChanged: false))
        #expect(plain["dialog"] == nil)
        let dialog = PendingDialog(kind: .confirm, message: "Sure?", url: "https://x.test/")
        let withDialog = try JSONValue(encoding: PageEvalResult(
            tab: "t1", url: "https://x.test/", generation: 1, value: .null, dialog: dialog))
        #expect(withDialog["dialog"]?["kind"] == .string("confirm"))
        #expect(try withDialog.decode(PageEvalResult.self).dialog == dialog)
        let navigation = PageNavigationResult(tab: "t1", url: "u", title: "", generation: 2, navigated: true)
        #expect(try JSONValue(encoding: navigation)["dialog"] == nil)
    }
}
