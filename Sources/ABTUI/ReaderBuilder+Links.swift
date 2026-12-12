import ABCore

/// Links that are only an image, and what focus mode needs to know of a field.
extension ReaderBuilder {
    private static let imageRoles: Set<String> = ["image", "img"]

    /// The alt text of a link that holds an image and no text of its own, as `<a><img alt="…"></a>`: the
    /// image's name, else the link's, else `image`. Nil for any other node, and for a link whose text
    /// reads on beside a small icon, such as `<a><img alt=""> Home</a>`.
    static func standaloneImageAlt(_ node: SnapshotNode) -> String? {
        guard node.role.lowercased() == "link", let image = firstImage(in: node.children) else { return nil }
        let alt = trimmed(image.name)
        // Text that only repeats the alt, as Chromium may expose it, is not text of the link's own.
        guard leafTexts(in: node.children).allSatisfy({ $0 == alt }) else { return nil }
        let label = trimmed(node.name)
        return alt.isEmpty ? (label.isEmpty ? "image" : label) : alt
    }

    private static func isImage(_ node: SnapshotNode) -> Bool {
        imageRoles.contains(node.role.lowercased())
    }

    private static func firstImage(in nodes: [SnapshotNode]) -> SnapshotNode? {
        for node in nodes {
            if isImage(node) { return node }
            if let image = firstImage(in: node.children) { return image }
        }
        return nil
    }

    /// The names of the leaves under `nodes` that are not images, with blank ones left out.
    private static func leafTexts(in nodes: [SnapshotNode]) -> [String] {
        nodes.flatMap { node -> [String] in
            if isImage(node) { return [] }
            guard node.children.isEmpty else { return leafTexts(in: node.children) }
            let text = trimmed(node.name)
            return text.isEmpty ? [] : [text]
        }
    }

    private static func trimmed(_ text: String) -> String {
        String(clean(text).drop { $0 == " " }.reversed().drop { $0 == " " }.reversed())
    }

    /// `.textInput` for a field that takes text, and `.search` as well for a searchbox.
    static func traits(of node: SnapshotNode) -> ReaderBlock.Traits {
        switch node.role.lowercased() {
        case "searchbox": [.search, .textInput]
        case "textbox": .textInput
        case "combobox" where SemanticTree.options(in: node).isEmpty: .textInput
        default: []
        }
    }
}
