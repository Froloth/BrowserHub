import ABCore
import Testing

/// A `<textarea>` says it takes several lines, so the TUI can open its drawer.
@Suite struct SnapshotMultilineStateTests {
    static func flattened(_ nodes: [SnapshotNode]) -> [SnapshotNode] {
        nodes.flatMap { [$0] + flattened($0.children) }
    }

    @Test func aTextareaCarriesTheMultilineState() {
        let raw = RawSnapshot(
            main: Raw.frame(
                "main",
                [
                    Node("textbox", "Reply", ["multiline": "true", "required": "true"]),
                    Node("textbox", "Email", ["multiline": "false"])
                ]))
        let nodes = Self.flattened(SnapshotNormalizer.normalize(raw, options: SnapshotOptions(mode: .full)))
        let reply = nodes.first { $0.name == "Reply" }
        let email = nodes.first { $0.name == "Email" }
        #expect(reply?.states == ["required", "multiline"])
        #expect(email?.states.isEmpty == true)
        #expect(
            Raw.render([Node("textbox", "Reply", ["multiline": "true"])]) == """
                - textbox "Reply" @e1 [multiline]

                """)
    }
}
