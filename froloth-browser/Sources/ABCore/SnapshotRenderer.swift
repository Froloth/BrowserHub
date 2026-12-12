/// Writes a snapshot in its two wire forms. Both are deterministic.
public enum SnapshotRenderer {
    /// The compact text form: a header line, then one line per node, two spaces of indent per level.
    ///
    ///     # snapshot gen=7 tab=t1 url=https://example.test/login title="Sign in"
    ///     - heading "Sign in" [level=1]
    ///     - textbox "Email" @e1
    ///     - iframe "Payment" @f1:
    ///       - textbox "Card number" @e2
    ///
    /// A `text` mode snapshot prints its Markdown after the header. A `--diff` snapshot prints removed nodes
    /// with `- ` and new or changed nodes with `+ `. Nodes a budget left out are counted on a `… N more` line.
    public static func text(_ snapshot: Snapshot) -> String {
        var output = header(snapshot)
        if let markdown = snapshot.markdown {
            output += markdown
            if let hint = snapshot.omittedHint {
                output += truncationLine(hint: hint)
            }
            return output
        }
        if let diff = snapshot.diff {
            if !diff.changed {
                output += noChangesLine
            }
            for node in diff.removed {
                write(node, depth: 0, bullet: "-", into: &output)
            }
            for node in diff.addedOrChanged {
                write(node, depth: 0, bullet: "+", into: &output)
            }
        } else {
            for node in snapshot.nodes {
                write(node, depth: 0, bullet: "-", into: &output)
            }
        }
        if let count = snapshot.omittedNodes, count > 0 {
            output += omissionLine(count: count, hint: snapshot.omittedHint ?? tokenHint, depth: 0)
        }
        return output
    }

    public static func json(_ snapshot: Snapshot) -> JSONValue {
        var object: [String: JSONValue] = [
            "generation": .number(Double(snapshot.generation)),
            "tab": .string(snapshot.tab),
            "url": .string(snapshot.url),
            "title": .string(SnapshotText.normalized(snapshot.title)),
            "nodes": .array(snapshot.nodes.map(json))
        ]
        if let markdown = snapshot.markdown { object["markdown"] = .string(markdown) }
        if let omittedNodes = snapshot.omittedNodes { object["omittedNodes"] = .number(Double(omittedNodes)) }
        if let omittedHint = snapshot.omittedHint { object["omittedHint"] = .string(omittedHint) }
        if let diff = snapshot.diff {
            object["diff"] = [
                "changed": .bool(diff.changed),
                "addedOrChanged": .array(diff.addedOrChanged.map(json)),
                "removed": .array(diff.removed.map(json))
            ]
        }
        return .object(object)
    }

    static let tokenHint = "increase --max-tokens"
    static let depthHint = "increase --depth"
    /// The line a `--diff` snapshot prints when nothing changed.
    public static let noChangesLine = "(no changes since last snapshot; run `snapshot` without --diff for full tree)\n"

    /// The first line of the text form, with its line break.
    public static func header(_ snapshot: Snapshot) -> String {
        var line =
            "# snapshot gen=\(snapshot.generation) tab=\(snapshot.tab) url=\(bare(snapshot.url))"
            + " title=\(quoted(SnapshotText.normalized(snapshot.title)))"
        if let diff = snapshot.diff {
            line += diff.changed ? " diff=changed" : " diff=unchanged"
        }
        return line + "\n"
    }

    static func truncationLine(hint: String) -> String {
        "… truncated (\(hint))\n"
    }

    /// The line that counts left-out nodes, indented to the depth the nodes would have had.
    static func omissionLine(count: Int, hint: String, depth: Int) -> String {
        String(repeating: "  ", count: depth) + "… \(count) more (\(hint))\n"
    }

    private static func write(_ node: SnapshotNode, depth: Int, bullet: Character, into output: inout String) {
        output += line(for: node, depth: depth, bullet: bullet)
        for child in node.children {
            write(child, depth: depth + 1, bullet: bullet, into: &output)
        }
        if let count = node.omittedChildren, count > 0 {
            output += omissionLine(count: count, hint: node.omittedHint ?? depthHint, depth: depth + 1)
        }
    }

    /// One node without its children, ending with `:` when children or an omission line follow.
    static func line(for node: SnapshotNode, depth: Int, bullet: Character) -> String {
        var output = String(repeating: "  ", count: depth) + "\(bullet) " + node.role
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
        let hasMore = !node.children.isEmpty || (node.omittedChildren ?? 0) > 0
        return output + (hasMore ? ":\n" : "\n")
    }

    private static func json(_ node: SnapshotNode) -> JSONValue {
        var object: [String: JSONValue] = ["role": .string(node.role)]
        if !node.name.isEmpty { object["name"] = .string(node.name) }
        if let ref = node.ref { object["ref"] = .string(ref.description) }
        if let value = node.value { object["value"] = .string(value) }
        if let level = node.level { object["level"] = .number(Double(level)) }
        if !node.states.isEmpty { object["states"] = .array(node.states.map(JSONValue.string)) }
        if !node.children.isEmpty { object["children"] = .array(node.children.map(json)) }
        if let omitted = node.omittedChildren { object["omittedChildren"] = .number(Double(omitted)) }
        if let hint = node.omittedHint { object["omittedHint"] = .string(hint) }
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
