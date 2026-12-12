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

@Suite struct StorageAndTransferProtocolTests {
    @Test func typedParamsPassTheCatalogCheck() throws {
        var cookie = CookieSetParams(session: .default, tab: .first, name: "sid", value: Redacted("v"))
        cookie.url = "https://example.test/"
        cookie.sameSite = .noRestriction
        cookie.secure = true
        let encodedCookie = try JSONValue(encoding: cookie)
        try CommandCatalog.validate(encodedCookie, for: .cookieSet)
        #expect(encodedCookie["sameSite"] == .string("None"))
        try CommandCatalog.validate(
            try JSONValue(encoding: CookieListParams(session: .default, domain: "example.test", showValues: true)),
            for: .cookieList)
        try CommandCatalog.validate(
            try JSONValue(encoding: CookieDeleteParams(session: .default, name: "sid", path: "/")), for: .cookieDelete)
        try CommandCatalog.validate(try JSONValue(encoding: PageTabParams(session: .default)), for: .cookieClear)
        try CommandCatalog.validate(
            try JSONValue(encoding: StorageParams(
                session: .default, sessionStorage: true, key: "k", value: Redacted("v"))),
            for: .storageSet)
        try CommandCatalog.validate(
            try JSONValue(encoding: StorageParams(session: .default, key: "k")), for: .storageGet)
        try CommandCatalog.validate(try JSONValue(encoding: StorageParams(session: .default)), for: .storageList)
        try CommandCatalog.validate(
            try JSONValue(encoding: DownloadWaitParams(session: .default, timeoutMs: 100, saveAs: "/tmp/r.txt")),
            for: .downloadWait)
        try CommandCatalog.validate(
            try JSONValue(encoding: PageUploadParams(session: .default, target: .css("#f"), files: ["/tmp/a"])),
            for: .pageUpload)
        try CommandCatalog.validate(
            try JSONValue(encoding: PagePDFParams(session: .default, outputPath: "/tmp/p.pdf", landscape: true)),
            for: .pagePDF)
    }

    @Test func storageKeysAreRequiredOnlyWhereTheyAreUsed() {
        #expect(throws: ABError.self) { try CommandCatalog.validate(["session": "s"], for: .storageGet) }
        #expect(throws: ABError.self) { try CommandCatalog.validate(["session": "s", "key": "k"], for: .storageSet) }
        #expect(throws: ABError.self) { try CommandCatalog.validate(["session": "s", "key": "k"], for: .storageList) }
        #expect(StorageParams(session: .default).scope == .local)
        #expect(StorageParams(session: .default, sessionStorage: true).scope == .session)
    }
}
