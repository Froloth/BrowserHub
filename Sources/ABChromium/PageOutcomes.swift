public import ABCore

/// An outcome that reports a JavaScript dialog left open by the command.
protocol DialogReporting {
    var dialog: PendingDialog? { get set }
}

public struct NavigationOutcome: Sendable, Equatable, DialogReporting {
    public var tab: String
    public var url: String
    public var title: String
    public var generation: Int
    public var navigated: Bool
    public var dialog: PendingDialog?
}

public struct ActionOutcome: Sendable, Equatable, DialogReporting {
    public var tab: String
    public var url: String
    public var generation: Int
    public var navigated: Bool
    public var domChanged: Bool
    public var snapshot: Snapshot?
    public var openedTab: TabID?
    public var dialog: PendingDialog?
}

public struct WaitOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var matched: Bool
}

public struct EvalOutcome: Sendable, Equatable, DialogReporting {
    public var tab: String
    public var url: String
    public var generation: Int
    public var value: JSONValue
    public var dialog: PendingDialog?
    /// Where the expression ran.
    public var world: ScriptWorld = .isolated
}

/// The dialog a `dialog accept` or `dialog dismiss` answered and the page state afterwards.
public struct DialogHandleOutcome: Sendable, Equatable {
    public var tab: TabID
    public var handled: PendingDialog
    public var accepted: Bool
    public var url: String
    public var generation: Int
    /// A further dialog that opened right after the answer.
    public var dialog: PendingDialog?
}

public struct ScreenshotOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var path: String?
    public var bytes: Int
    public var base64: String?
    /// The `<img>` elements in the viewport, read just before an inline capture. Nil otherwise.
    public var images: [PageImageRect]?
}

public struct PropertyOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var property: PageProperty
    public var value: JSONValue
}

/// The unnormalized accessibility trees of a tab together with the page location they were read from.
public struct CollectedRawSnapshot: Sendable, Equatable {
    public var raw: RawSnapshot
    public var url: String
    public var title: String
}

/// The location and title of the main frame at the time they were read.
struct PageSummary: Sendable, Equatable {
    var url: String
    var title: String
}

/// The files a file input holds after `page.upload`.
public struct UploadOutcome: Sendable, Equatable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var files: [String]
}

/// How `printPDF` lays out the page.
public struct PDFOptions: Sendable, Equatable {
    public var landscape: Bool
    public var background: Bool
    /// Also return the bytes in base64.
    public var inline: Bool

    public init(landscape: Bool = false, background: Bool = false, inline: Bool = false) {
        self.landscape = landscape
        self.background = background
        self.inline = inline
    }
}
