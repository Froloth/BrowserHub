public import ABCore

/// Params of `dialog.status` and `dialog.dismiss`.
public struct DialogParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?

    public init(session: SessionID, tab: TabID? = nil) {
        self.session = session
        self.tab = tab
    }
}

/// Params of `dialog.accept`.
public struct DialogAcceptParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    /// The answer to a `prompt()` dialog.
    public var text: String?
    public var timeoutMs: Int?

    public init(session: SessionID, tab: TabID? = nil, text: String? = nil, timeoutMs: Int? = nil) {
        self.session = session
        self.tab = tab
        self.text = text
        self.timeoutMs = timeoutMs
    }
}

public struct DialogStatusResult: Sendable, Equatable, Codable {
    public var tab: TabID
    /// The open dialog, or nil when none blocks the tab.
    public var dialog: PendingDialog?

    public init(tab: TabID, dialog: PendingDialog?) {
        self.tab = tab
        self.dialog = dialog
    }
}

public struct DialogHandleResult: Sendable, Equatable, Codable {
    public var tab: TabID
    /// The dialog that was answered.
    public var handled: PendingDialog
    public var accepted: Bool
    public var url: String
    public var generation: Int
    /// A further dialog that opened right after the answer, if any.
    public var dialog: PendingDialog?

    public init(
        tab: TabID,
        handled: PendingDialog,
        accepted: Bool,
        url: String,
        generation: Int,
        dialog: PendingDialog? = nil
    ) {
        self.tab = tab
        self.handled = handled
        self.accepted = accepted
        self.url = url
        self.generation = generation
        self.dialog = dialog
    }
}
