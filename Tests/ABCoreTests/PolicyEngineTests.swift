import ABCore
import Testing

@Suite struct PolicyEngineTests {
    @Test(arguments: [
        "example.com", "EXAMPLE.com", "*.example.com", "localhost", "127.0.0.1", "a-b.example.co", "[::1]"
    ])
    func validDomainPatternsParse(raw: String) throws {
        let pattern = try DomainPattern(parsing: raw)
        #expect(pattern.description == raw.lowercased())
    }

    @Test(arguments: [
        "", "*.", "*", "https://example.com", "example.com:8080", "example.com/path", "exa mple.com",
        "-bad.example.com", "a..b", "*.*.example.com", "ex\u{7}ample.com"
    ])
    func invalidDomainPatternsAreRejected(raw: String) {
        let error = #expect(throws: ABError.self) { try DomainPattern(parsing: raw) }
        #expect(error?.code == .invalidArguments)
    }

    @Test func exactHostsMatchCaseInsensitivelyWhateverTheSchemeAndPort() throws {
        let engine = try PolicyEngine(PolicyConfig(allowDomains: ["Example.com"]))
        #expect(engine.violation(forURL: "https://example.com/a") == nil)
        #expect(engine.violation(forURL: "http://EXAMPLE.COM:8443/a?b#c") == nil)
        #expect(engine.violation(forURL: "https://example.com./trailing-dot") == nil)
        #expect(engine.violation(forURL: "https://www.example.com/") != nil)
        #expect(engine.violation(forURL: "https://example.com.evil.test/") != nil)
        #expect(engine.violation(forURL: "https://evil.test/?next=https://example.com") != nil)
    }

    @Test func wildcardsMatchSubdomainsButNotTheApex() throws {
        let engine = try PolicyEngine(PolicyConfig(allowDomains: ["*.example.com"]))
        #expect(engine.violation(forURL: "https://a.example.com/") == nil)
        #expect(engine.violation(forURL: "https://a.b.example.com/") == nil)
        #expect(engine.violation(forURL: "https://example.com/") != nil)
        #expect(engine.violation(forURL: "https://badexample.com/") != nil)
    }

    @Test func denyRulesWinOverAllowRules() throws {
        let engine = try PolicyEngine(
            PolicyConfig(allowDomains: ["*.example.com", "example.com"], denyDomains: ["admin.example.com"]))
        #expect(engine.violation(forURL: "https://shop.example.com/") == nil)
        #expect(engine.violation(forURL: "https://admin.example.com/")?.contains("deny rule") == true)
        let error = #expect(throws: ABError.self) { try engine.checkNavigation(to: "https://admin.example.com/x") }
        #expect(error?.code == .policyBlocked)
        #expect(error?.code.exitCode == .policyBlocked)
        #expect(error?.details?["url"] == .string("https://admin.example.com/x"))
    }

    @Test func aDenyListAloneAllowsEverythingElse() throws {
        let engine = try PolicyEngine(PolicyConfig(denyDomains: ["*.ads.test"]))
        #expect(engine.violation(forURL: "https://news.test/") == nil)
        #expect(engine.violation(forURL: "https://x.ads.test/") != nil)
        #expect(engine.violation(forURL: "data:text/html,hi") == nil)
    }

    @Test func urlsWithoutAHostAreAllowedOnlyWithoutAnAllowlist() throws {
        let engine = try PolicyEngine(PolicyConfig(allowDomains: ["example.com"]))
        #expect(engine.violation(forURL: "about:blank") == nil)
        #expect(engine.violation(forURL: "data:text/html,hi") != nil)
        #expect(engine.violation(forURL: "file:///etc/passwd") != nil)
        #expect(PolicyEngine.permissive.violation(forURL: "data:text/html,hi") == nil)
    }

    @Test func ipv6HostsMatchBracketedPatterns() throws {
        let engine = try PolicyEngine(PolicyConfig(allowDomains: ["[::1]"]))
        #expect(engine.violation(forURL: "http://[::1]:8080/") == nil)
        #expect(engine.violation(forURL: "http://127.0.0.1:8080/") != nil)
    }

    @Test func evalIsBlockedOnlyWhenTheConfigSaysSo() throws {
        try PolicyEngine.permissive.checkEval()
        let engine = try PolicyEngine(PolicyConfig(allowEval: false))
        let error = #expect(throws: ABError.self) { try engine.checkEval() }
        #expect(error?.code == .policyBlocked)
    }

    @Test func invalidRulesFailWhenTheEngineIsBuilt() {
        let error = #expect(throws: ABError.self) {
            try PolicyEngine(PolicyConfig(denyDomains: ["https://example.com"]))
        }
        #expect(error?.code == .invalidArguments)
    }

    @Test func theEnvironmentGivesListsAndTheEvalSwitch() throws {
        let config = try PolicyConfig.fromEnvironment([
            "FROLOTH_BROWSER_ALLOW_DOMAINS": "example.com, *.example.org\nexample.com",
            "FROLOTH_BROWSER_DENY_DOMAINS": "bad.test",
            "FROLOTH_BROWSER_NO_EVAL": "true"
        ])
        #expect(config.allowDomains == ["example.com", "*.example.org"])
        #expect(config.denyDomains == ["bad.test"])
        #expect(!config.allowEval)
        #expect(try PolicyConfig.fromEnvironment([:]).isPermissive)
        #expect(try PolicyConfig.fromEnvironment(["FROLOTH_BROWSER_NO_EVAL": "0"]).allowEval)
        let error = #expect(throws: ABError.self) {
            try PolicyConfig.fromEnvironment(["FROLOTH_BROWSER_NO_EVAL": "maybe"])
        }
        #expect(error?.code == .invalidArguments)
    }

    @Test func mergingKeepsTheRulesOfBoth() {
        let merged = PolicyConfig(allowDomains: ["a.test"], allowEval: true)
            .merging(PolicyConfig(allowDomains: ["A.test", "b.test"], denyDomains: ["c.test"], allowEval: false))
        #expect(merged.allowDomains == ["a.test", "b.test"])
        #expect(merged.denyDomains == ["c.test"])
        #expect(!merged.allowEval)
    }
}
