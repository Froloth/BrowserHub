import ABCore
import Foundation
import Testing

/// The `text=` and `role=` grammar, its canonical form, and matching against a cleaned-up tree.
@Suite struct SelectorTests {
    struct Valid: Sendable, CustomTestStringConvertible {
        var input: String
        var expected: ActionTarget
        var canonical: String

        init(_ input: String, _ expected: ActionTarget, _ canonical: String) {
            self.input = input
            self.expected = expected
            self.canonical = canonical
        }

        var testDescription: String { input }
    }

    static let valid: [Valid] = [
        Valid("text=Sign in", .text(TextSelector(query: "Sign in", exact: false)), "text=Sign in"),
        Valid("text=  Sign \n  in ", .text(TextSelector(query: "Sign in", exact: false)), "text=Sign in"),
        Valid(#"text="Sign in""#, .text(TextSelector(query: "Sign in", exact: true)), #"text="Sign in""#),
        Valid("text= 'Sign in' ", .text(TextSelector(query: "Sign in", exact: true)), #"text="Sign in""#),
        Valid(#"text="Say \"hi\" \\ bye""#, .text(TextSelector(query: #"Say "hi" \ bye"#, exact: true)),
              #"text="Say \"hi\" \\ bye""#),
        Valid(#"text='it\'s'"#, .text(TextSelector(query: "it's", exact: true)), #"text="it's""#),
        Valid("text=a=b[c]", .text(TextSelector(query: "a=b[c]", exact: false)), "text=a=b[c]"),
        Valid("role=button", .role(RoleSelector(role: "button")), "role=button"),
        Valid("role=h1x2", .role(RoleSelector(role: "h1x2")), "role=h1x2"),
        Valid(
            #"role=button[name="Continue"]"#, .role(RoleSelector(role: "button", name: "Continue", exact: true)),
            #"role=button[name="Continue"]"#),
        Valid(
            "role=button[name=cont]", .role(RoleSelector(role: "button", name: "cont", exact: false)),
            #"role=button[name="cont"][exact=false]"#),
        Valid(
            #"role=link[name='Reset it'][exact=false]"#,
            .role(RoleSelector(role: "link", name: "Reset it", exact: false)),
            #"role=link[name="Reset it"][exact=false]"#),
        Valid(
            "role=link[exact=true][name=reset]", .role(RoleSelector(role: "link", name: "reset", exact: true)),
            #"role=link[name="reset"]"#),
        Valid(
            "role=heading[level=1]", .role(RoleSelector(role: "heading", level: 1)), "role=heading[level=1]"),
        Valid(
            #"role=heading[level=12][name="A ] b"]"#,
            .role(RoleSelector(role: "heading", name: "A ] b", exact: true, level: 12)),
            #"role=heading[name="A ] b"][level=12]"#)
    ]

    @Test(arguments: valid)
    func validSelectorsParseAndRoundTrip(_ example: Valid) throws {
        let target = try ActionTarget(parsing: example.input)
        #expect(target == example.expected)
        #expect(target.description == example.canonical)
        #expect(try ActionTarget(parsing: target.description) == target)
        let decoded = try JSONDecoder().decode(ActionTarget.self, from: try JSONEncoder().encode(target))
        #expect(decoded == target)
    }

    static let invalid = [
        "text=", "text=   ", #"text="""#, #"text="open"#, #"text="a" b"#, #"text="a\nb""#, "text='a",
        "role=", "role=Button", "role=button x", "role=but-ton", "role=button[", "role=button[name=a",
        "role=button[name=]", #"role=button[name=""]"#, "role=button[name=a][name=b]", "role=button[label=a]",
        "role=button[exact=true]", "role=button[name=a][exact=yes]", "role=heading[level=0]",
        "role=heading[level=-1]", "role=heading[level=1.5]", "role=heading[level=]", "role=button[name=a]x",
        "role=button[name]", #"role=button[name="a"x]"#, "role=heading[level=99999]", "roles=button", "xpath=//a"
    ]

    @Test(arguments: invalid)
    func invalidSelectorsAreUsageErrors(_ input: String) {
        let error = #expect(throws: ABError.self) { try ActionTarget(parsing: input) }
        #expect(error?.code == .invalidArguments)
    }

    @Test func refsEncodeAsTheirTextForm() throws {
        let refs: [Ref] = [.element(12), .frame(2)]
        let data = try JSONEncoder().encode(refs)
        #expect(String(bytes: data, encoding: .utf8) == #"["@e12","@f2"]"#)
        #expect(try JSONDecoder().decode([Ref].self, from: data) == refs)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(Ref.self, from: Data(#""e12""#.utf8)) }
    }

    @Test func countAcceptsSelectorsButNotRefs() throws {
        try PageProperty.count.validate(target: .css("li"), attribute: nil)
        try PageProperty.count.validate(target: .text(TextSelector(query: "a", exact: false)), attribute: nil)
        try PageProperty.count.validate(target: .role(RoleSelector(role: "button")), attribute: nil)
        let error = #expect(throws: ABError.self) {
            try PageProperty.count.validate(target: .elementRef(1), attribute: nil)
        }
        #expect(error?.code == .invalidArguments)
    }

    // MARK: - Matching

    private static let fullTree = SnapshotNormalizer.normalize(
        LoginPage.raw, options: SnapshotOptions(mode: .full, maxNameLength: 0))

    private func matches(_ selector: String) throws -> [SnapshotNode] {
        SelectorMatcher.matchingNodes(for: try ActionTarget(parsing: selector), in: Self.fullTree)
    }

    @Test func roleMatchesByRoleNameAndLevel() throws {
        let email = try matches(#"role=textbox[name="Email"]"#)
        #expect(email.map(\.key) == [Raw.key("main", LoginPage.emailBackend)])
        #expect(try matches("role=textbox").map(\.name) == ["Email", "Password", "Card number"])
        #expect(try matches("role=textbox[name=card]").map(\.name) == ["Card number"])
        #expect(try matches(#"role=textbox[name="card number"]"#).isEmpty)
        #expect(try matches(#"role=textbox[name="card number"][exact=false]"#).map(\.name) == ["Card number"])
        #expect(try matches("role=heading[level=1]").map(\.name) == ["Sign in"])
        #expect(try matches("role=heading[level=2]").isEmpty)
        let frameKey = Raw.key("main", LoginPage.frameOwnerBackend)
        #expect(try matches(#"role=iframe[name="Payment"]"#).map(\.key) == [frameKey])
    }

    @Test func textMatchesTheInnermostNodeWithIdentity() throws {
        let forgot = try matches("text=forgot your")
        #expect(forgot.map(\.role) == [AXRole.text])
        #expect(forgot.first?.key?.document == Raw.document("main"))
        #expect(try matches("text=remember").map(\.role) == ["checkbox"])
        #expect(try matches(#"text="Sign in""#).map(\.role) == ["heading"])
        #expect(try matches(#"text="sign in""#).isEmpty)
        #expect(try matches("text=sign in").map(\.role) == ["heading"])
        #expect(try matches("text=Card").map(\.role) == ["textbox"])

        let nested = SnapshotNormalizer.normalize(
            RawSnapshot(main: Raw.frame("main", [Node("group", "Save all", [:], [Node("button", "Save")])])),
            options: SnapshotOptions(mode: .full, maxNameLength: 0))
        let saves = SelectorMatcher.matchingNodes(for: try ActionTarget(parsing: "text=save"), in: nested)
        #expect(saves.map(\.name) == ["Save"])
        let all = SelectorMatcher.matchingNodes(for: try ActionTarget(parsing: "text=save all"), in: nested)
        #expect(all.map(\.name) == ["Save all"])
    }

    @Test func textNeverMatchesPasswordValues() throws {
        let raw = RawSnapshot(
            main: Raw.frame(
                "main", [Node("textbox", "Secret", value: "hunter2", protected: true, ["focusable": "true"])]))
        let nodes = SnapshotNormalizer.normalize(raw, options: SnapshotOptions(mode: .full, maxNameLength: 0))
        #expect(SelectorMatcher.matchingNodes(for: try ActionTarget(parsing: "text=hunter2"), in: nodes).isEmpty)
        #expect(SelectorMatcher.matchingNodes(for: try ActionTarget(parsing: "text=secret"), in: nodes).count == 1)
    }

    @Test func textRunsKeepTheIdentityOfTheirFirstTextNode() {
        let raw = RawSnapshot(
            main: Raw.frame(
                "main",
                [Node("paragraph", "", backend: 70, [:], [Node(AXRole.text, "Hello ", backend: 71), .text("world")])]))
        let nodes = SnapshotNormalizer.normalize(raw, options: SnapshotOptions(mode: .full))
        #expect(nodes.map(\.name) == ["Hello world"])
        #expect(nodes.first?.key == Raw.key("main", 71))
        // Text keys are internal: refs and the wire form are unchanged.
        #expect(nodes.first?.ref == nil)
    }
}
