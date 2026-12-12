/// One loaded document in one frame. A navigation of the frame gives it a new `loaderID`.
public struct FrameDocument: Sendable, Hashable, Codable {
    public var frameID: String
    public var loaderID: String

    public init(frameID: String, loaderID: String) {
        self.frameID = frameID
        self.loaderID = loaderID
    }
}

/// Identity of a DOM node. It is stable for as long as the node's document lives.
public struct NodeKey: Sendable, Hashable, Codable {
    public var document: FrameDocument
    public var backendNodeID: Int

    public init(document: FrameDocument, backendNodeID: Int) {
        self.document = document
        self.backendNodeID = backendNodeID
    }
}

/// Role names the normalizer gives a meaning to.
///
/// The engine adapter passes roles in lower case. Two names are reserved and must be mapped by the
/// adapter: `document` for the root of a frame and `text` for a run of static text. Every other role
/// keeps the engine's or ARIA's name.
public enum AXRole {
    public static let document = "document"
    public static let text = "text"
    public static let iframe = "iframe"
    public static let heading = "heading"
    public static let lineBreak = "linebreak"

    /// Roles that add no meaning. Their content moves up to the parent.
    static let transparent: Set<String> = [
        "generic", "none", "presentation", "labeltext", "iframepresentational", "menulistpopup"
    ]

    /// Roles that are dropped with everything inside them.
    static let dropped: Set<String> = ["inlinetextbox", "listmarker"]

    /// Roles a user acts on. A node with one of these roles gets a ref.
    static let interactive: Set<String> = [
        "button", "checkbox", "colorwell", "combobox", "date", "disclosuretriangle", "link", "listbox", "menuitem",
        "menuitemcheckbox", "menuitemradio", "option", "radio", "searchbox", "slider", "spinbutton", "switch", "tab",
        "textbox", "treeitem"
    ]

    /// Unnamed wrappers that are replaced by their only child.
    static let collapsible: Set<String> = ["group", "listitem", "paragraph"]

    /// Containers the interactive view keeps, named or not, when they hold something it keeps.
    static let landmarks: Set<String> = [
        "banner", "complementary", "contentinfo", "dialog", "main", "navigation", "region", "search"
    ]

    /// Containers the interactive view keeps only when they have a name.
    static let namedGroups: Set<String> = [
        "form", "group", "menu", "menubar", "radiogroup", "tablist", "tabpanel", "toolbar"
    ]

    /// Messages for the user. The interactive view keeps them with their text.
    static let live: Set<String> = ["alert", "alertdialog", "status"]
}

/// One accessibility node as the engine reports it, before any cleanup.
public struct RawAXNode: Sendable, Equatable, Codable {
    /// Unique within its frame.
    public var id: String
    public var childIDs: [String]
    public var backendNodeID: Int?
    /// True when the engine marks the node as not exposed to assistive technology.
    public var isIgnored: Bool
    public var role: String
    public var name: String
    public var value: String?
    /// True for a field whose content is secret, such as a password field. Its value is never emitted.
    public var isProtected: Bool
    /// State properties by ARIA name with the value in text form: `checked` is `true`, `false` or `mixed`,
    /// `level` is a number, and so on. Unknown properties are ignored.
    public var properties: [String: String]
    /// Whether any part of the node is visible in the main viewport. Nil when the engine did not check.
    public var inViewport: Bool?

    public init(
        id: String,
        role: String,
        name: String = "",
        value: String? = nil,
        backendNodeID: Int? = nil,
        isIgnored: Bool = false,
        isProtected: Bool = false,
        properties: [String: String] = [:],
        childIDs: [String] = []
    ) {
        self.id = id
        self.role = role
        self.name = name
        self.value = value
        self.backendNodeID = backendNodeID
        self.isIgnored = isIgnored
        self.isProtected = isProtected
        self.properties = properties
        self.childIDs = childIDs
    }
}

/// The accessibility tree of one frame.
public struct RawFrame: Sendable, Equatable, Codable {
    public var document: FrameDocument
    /// The element that hosts this frame, in the parent frame's document. Nil for the main frame.
    public var owner: NodeKey?
    /// The id of the root node. Its content is emitted; the root itself is not.
    public var rootID: String
    public var nodes: [RawAXNode]

    public init(document: FrameDocument, owner: NodeKey? = nil, rootID: String, nodes: [RawAXNode]) {
        self.document = document
        self.owner = owner
        self.rootID = rootID
        self.nodes = nodes
    }
}

/// Everything the engine collected for one snapshot of a tab.
public struct RawSnapshot: Sendable, Equatable, Codable {
    public var main: RawFrame
    /// Frames below the main frame, at any depth and in any order.
    public var childFrames: [RawFrame]

    public init(main: RawFrame, childFrames: [RawFrame] = []) {
        self.main = main
        self.childFrames = childFrames
    }
}
