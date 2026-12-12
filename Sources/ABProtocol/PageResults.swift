public import ABCore

/// The result of `page.open`, `page.back`, `page.forward`, and `page.reload`.
public struct PageNavigationResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var title: String
    public var generation: Int
    public var navigated: Bool
    /// A JavaScript dialog that opened during the command and now blocks the page.
    public var dialog: PendingDialog?

    public init(
        tab: String,
        url: String,
        title: String,
        generation: Int,
        navigated: Bool,
        dialog: PendingDialog? = nil
    ) {
        self.tab = tab
        self.url = url
        self.title = title
        self.generation = generation
        self.navigated = navigated
        self.dialog = dialog
    }
}

/// The result of `page.click`, `page.fill`, `page.type`, and `page.press`.
public struct ActionResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var navigated: Bool
    public var domChanged: Bool
    public var snapshot: Snapshot?
    public var openedTab: TabID?
    /// A JavaScript dialog that opened during the action and now blocks the page.
    public var dialog: PendingDialog?

    public init(
        tab: String,
        url: String,
        generation: Int,
        navigated: Bool,
        domChanged: Bool,
        snapshot: Snapshot? = nil,
        openedTab: TabID? = nil,
        dialog: PendingDialog? = nil
    ) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.navigated = navigated
        self.domChanged = domChanged
        self.snapshot = snapshot
        self.openedTab = openedTab
        self.dialog = dialog
    }
}

/// The result of `page.eval`. When a dialog opened before the script finished, `value` is null.
public struct PageEvalResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var value: JSONValue
    /// A JavaScript dialog that opened during the script and now blocks the page.
    public var dialog: PendingDialog?
    /// Where the expression ran. `main` is visible to the page.
    public var world: ScriptWorld?

    public init(
        tab: String, url: String, generation: Int, value: JSONValue, dialog: PendingDialog? = nil,
        world: ScriptWorld? = nil
    ) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.value = value
        self.dialog = dialog
        self.world = world
    }
}
