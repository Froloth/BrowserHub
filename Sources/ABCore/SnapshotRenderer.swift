/// Writes a snapshot in its two wire forms. Both are deterministic.
public enum SnapshotRenderer {
    /// The compact text form: a header line, then one line per node, two spaces of indent per level.
    ///
    ///     # snapshot gen=7 tab=t1 url=https://example.test/login title="Sign in"
    ///     - heading "Sign in" [level=1]
    ///     - textbox "Email" @e1
    ///     - iframe "Payment" @f1:
    ///       - textbox "Card number" @e2
    public static func text(_ snapshot: Snapshot) -> String {
        var output =
            "# snapshot gen=\(snapshot.generation) tab=\(snapshot.tab) url=\(bare(snapshot.url))"
            + " title=\(quoted(SnapshotText.normalized(snapshot.title)))\n"
        for node in snapshot.nodes {
            write(node, depth: 0, into: &output)
        }
        return output
    }

    public static func json(_ snapshot: Snapshot) -> JSONValue {
        [
            "generation": .number(Double(snapshot.generation)),
            "tab": .string(snapshot.tab),
            "url": .string(snapshot.url),
            "title": .string(SnapshotText.normalized(snapshot.title)),
            "nodes": .array(snapshot.nodes.map(json)),
        ]
    }

    private static func write(_ node: SnapshotNode, depth: Int, into output: inout String) {
        output += String(repeating: "  ", count: depth) + "- " + node.role
        if !node.name.isEmpty {
            output += " " + quoted(node.name)
        }
        if let ref = node.ref {
            output += " \(ref)"
        }
        var attributes: [String] = []
        if let value = node.value {
            attributes.append("value=" + quoted(value))
        }
        if let level = node.level {
            attributes.append("level=\(level)")
        }
        attributes += node.states
        if !attributes.isEmpty {
            output += " [" + attributes.joined(separator: ", ") + "]"
        }
        output += node.children.isEmpty ? "\n" : ":\n"
        for child in node.children {
            write(child, depth: depth + 1, into: &output)
        }
    }

    private static func json(_ node: SnapshotNode) -> JSONValue {
        var object: [String: JSONValue] = ["role": .string(node.role)]
        if !node.name.isEmpty { object["name"] = .string(node.name) }
        if let ref = node.ref { object["ref"] = .string(ref.description) }
        if let value = node.value { object["value"] = .string(value) }
        if let level = node.level { object["level"] = .number(Double(level)) }
        if !node.states.isEmpty { object["states"] = .array(node.states.map(JSONValue.string)) }
        if !node.children.isEmpty { object["children"] = .array(node.children.map(json)) }
        return .object(object)
    }

    private static func quoted(_ text: String) -> String {
        var result = "\""
        for character in text {
            if character == "\"" || character == "\\" {
                result.append("\\")
            }
            result.append(character)
        }
        return result + "\""
    }

    /// A header field without quotes must not contain a space, or it could look like another field.
    private static func bare(_ text: String) -> String {
        SnapshotText.normalized(text).replacing(" ", with: "%20").replacing("\"", with: "%22")
    }
}
