import ABCore

/// A raw accessibility node written as a nested value, so a test reads like the page it describes.
struct Node {
    var role: String
    var name = ""
    var value: String?
    var backend: Int?
    var isIgnored = false
    var isProtected = false
    var properties: [String: String] = [:]
    var children: [Self] = []

    init(
        _ role: String, _ name: String = "", value: String? = nil, backend: Int? = nil, ignored: Bool = false,
        protected: Bool = false, _ properties: [String: String] = [:], _ children: [Self] = []
    ) {
        self.role = role
        self.name = name
        self.value = value
        self.backend = backend
        self.isIgnored = ignored
        self.isProtected = protected
        self.properties = properties
        self.children = children
    }

    static func text(_ content: String) -> Self { Self(AXRole.text, content) }
}

enum Raw {
    static func document(_ frameID: String, loader: String = "L1") -> FrameDocument {
        FrameDocument(frameID: frameID, loaderID: loader)
    }

    /// Flattens nested nodes into a frame. Node ids count up in document order from 1 (the root).
    /// A node without an explicit backend id gets its node id as backend id.
    static func frame(
        _ frameID: String, loader: String = "L1", owner: NodeKey? = nil, _ content: [Node]
    ) -> RawFrame {
        var nodes: [RawAXNode] = []
        var counter = 0
        func add(_ node: Node) -> String {
            counter += 1
            let number = counter
            let slot = nodes.count
            nodes.append(
                RawAXNode(
                    id: "\(number)", role: node.role, name: node.name, value: node.value,
                    backendNodeID: node.backend ?? number, isIgnored: node.isIgnored, isProtected: node.isProtected,
                    properties: node.properties))
            nodes[slot].childIDs = node.children.map(add)
            return "\(number)"
        }
        let rootID = add(Node(AXRole.document, "", [:], content))
        return RawFrame(document: document(frameID, loader: loader), owner: owner, rootID: rootID, nodes: nodes)
    }

    static func key(_ frameID: String, _ backend: Int, loader: String = "L1") -> NodeKey {
        NodeKey(document: document(frameID, loader: loader), backendNodeID: backend)
    }

    /// Normalizes, assigns refs from a fresh table and renders the node lines without the header.
    static func render(_ raw: RawSnapshot, mode: SnapshotMode = .full) -> String {
        var table = RefTable()
        return render(raw, mode: mode, table: &table)
    }

    static func render(_ raw: RawSnapshot, mode: SnapshotMode = .full, table: inout RefTable) -> String {
        var nodes = SnapshotNormalizer.normalize(raw, options: SnapshotOptions(mode: mode))
        table.assign(to: &nodes)
        let snapshot = Snapshot(tab: "t1", url: "about:blank", title: "", generation: table.generation, nodes: nodes)
        let lines = SnapshotRenderer.text(snapshot).split(separator: "\n", omittingEmptySubsequences: false)
        return String(lines.dropFirst().joined(separator: "\n"))
    }

    static func render(_ content: [Node], mode: SnapshotMode = .full) -> String {
        render(RawSnapshot(main: frame("main", content)), mode: mode)
    }
}

/// The login page of the architecture document: a form, a paragraph with a link, and a payment frame.
enum LoginPage {
    static let emailBackend = 11
    static let frameOwnerBackend = 40

    static var raw: RawSnapshot {
        let main = Raw.frame(
            "main",
            [
                Node(
                    "generic", "", [:],
                    [
                        Node("heading", "Sign in", ["level": "1"], [.text("Sign in")]),
                        Node("labeltext", "", [:], [.text("Email")]),
                        Node("textbox", "Email", backend: emailBackend, ["focusable": "true"]),
                        Node("labeltext", "", [:], [.text("Password")]),
                        Node("textbox", "Password", protected: true, ["focusable": "true"]),
                        Node(
                            "labeltext", "", [:],
                            [
                                Node("checkbox", "Remember me", ["checked": "true", "focusable": "true"]),
                                .text("Remember me")
                            ]),
                        Node("button", "Continue", ["focusable": "true"], [.text("Continue")]),
                        Node(
                            "paragraph", "", [:],
                            [
                                .text("Forgot your password? "),
                                Node("link", "Reset it", ["focusable": "true"], [.text("Reset it")])
                            ]),
                        Node("iframe", "Payment", backend: frameOwnerBackend)
                    ])
            ])
        let payment = Raw.frame(
            "payment", owner: Raw.key("main", frameOwnerBackend),
            [
                Node(
                    "labeltext", "", [:],
                    [.text("Card number "), Node("textbox", "Card number", ["focusable": "true"])])
            ])
        return RawSnapshot(main: main, childFrames: [payment])
    }
}
