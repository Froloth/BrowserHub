public import ABCore

/// Params of `control.status`. With `owner` the result says whether that owner holds the lease.
public struct ControlStatusParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var owner: ControlOwner?

    public init(session: SessionID, owner: ControlOwner? = nil) {
        self.session = session
        self.owner = owner
    }
}

/// Who controls a session. The owner token of a lease is never part of it.
public struct ControlStatusResult: Sendable, Equatable, Codable {
    public var session: SessionID
    public var state: ControlStateName
    /// Why control was offered: `agentRequested`, `gateDetected`, or `humanRequested`.
    public var reason: String?
    /// What the agent said when it asked for a person.
    public var reasonText: String?
    public var gate: GateInfo?
    /// Whether the `owner` of the request holds the lease. Nil when the request named no owner.
    public var held: Bool?

    public init(session: SessionID, state: ControlState, heldBy owner: ControlOwner? = nil) {
        self.session = session
        self.state = state.name
        if case .handoffRequested(let reason) = state {
            self.reason = reason.name
            switch reason {
            case .agentRequested(let text): self.reasonText = text
            case .gateDetected(let gate): self.gate = gate
            case .humanRequested: break
            }
        }
        self.held = owner.map(state.isHeld)
    }
}

public struct ControlRequestHumanParams: Sendable, Equatable, Codable {
    public static let maxReasonLength = 200

    public var session: SessionID
    public var reason: String?

    public init(session: SessionID, reason: String? = nil) {
        self.session = session
        self.reason = reason
    }

    /// The reason without line breaks or control characters, cut to 200 characters. Nil when empty.
    public func normalizedReason() -> String? {
        guard let reason else { return nil }
        let cleaned = reason.unicodeScalars
            .map { $0.properties.generalCategory == .control ? " " : String($0) }
            .joined()
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
        return cleaned.isEmpty ? nil : String(cleaned.prefix(Self.maxReasonLength))
    }
}

public struct ControlTakeoverParams: Sendable, Equatable, Codable {
    public var session: SessionID
    /// Defaults to the owner the CLI uses.
    public var owner: ControlOwner?
    /// True relaunches a headless session with a window before the person takes over.
    public var headed: Bool?

    public init(session: SessionID, owner: ControlOwner? = nil, headed: Bool? = nil) {
        self.session = session
        self.owner = owner
        self.headed = headed
    }
}

public struct ControlTakeoverResult: Sendable, Equatable, Codable {
    public var session: SessionID
    public var state: ControlStateName
    /// False when the owner already held the lease.
    public var changed: Bool
    /// True when the browser was relaunched with a window.
    public var relaunched: Bool
    public var headless: Bool

    public init(session: SessionID, state: ControlStateName, changed: Bool, relaunched: Bool, headless: Bool) {
        self.session = session
        self.state = state
        self.changed = changed
        self.relaunched = relaunched
        self.headless = headless
    }
}

public struct ControlHandbackParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var owner: ControlOwner?
    public var force: Bool?

    public init(session: SessionID, owner: ControlOwner? = nil, force: Bool? = nil) {
        self.session = session
        self.owner = owner
        self.force = force
    }
}

public struct ControlHandbackResult: Sendable, Equatable, Codable {
    public var session: SessionID
    public var state: ControlStateName
    /// Whether the active tab is somewhere else than at takeover. False when only a request was withdrawn.
    public var urlChanged: Bool
    /// True when `force` took the lease from another owner.
    public var forced: Bool
    /// Tabs whose element refs were cleared.
    public var clearedTabs: Int

    public init(session: SessionID, state: ControlStateName, urlChanged: Bool, forced: Bool, clearedTabs: Int) {
        self.session = session
        self.state = state
        self.urlChanged = urlChanged
        self.forced = forced
        self.clearedTabs = clearedTabs
    }
}

public struct ControlWaitParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var timeoutMs: Int?

    public init(session: SessionID, timeoutMs: Int? = nil) {
        self.session = session
        self.timeoutMs = timeoutMs
    }
}

public struct ControlWaitResult: Sendable, Equatable, Codable {
    public var session: SessionID
    public var state: ControlStateName
    /// False when the agent already had control and nothing was waited for.
    public var waited: Bool
    /// `urlChanged` of the handback that ended the wait. Nil when no person had taken over.
    public var urlChanged: Bool?

    public init(session: SessionID, state: ControlStateName, waited: Bool, urlChanged: Bool? = nil) {
        self.session = session
        self.state = state
        self.waited = waited
        self.urlChanged = urlChanged
    }
}

/// What a person in control can do through `control.humanInput`.
public enum HumanAction: String, Sendable, Codable, CaseIterable {
    case click
    case fill
    case type
    case press
    case navigate
    case back
    case forward
    case reload
    case tabSwitch
    /// A left click at a viewport point, for the pixel view.
    case mouseClick
    /// A turn of the wheel at a viewport point, for the pixel view.
    case mouseScroll
}

/// Params of `control.humanInput`: one semantic action of the person who holds the lease.
public struct HumanInputParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var owner: ControlOwner
    public var action: HumanAction
    public var tab: TabID?
    public var target: ActionTarget?
    /// The text of `fill` and `type`. Redacted so it never reaches a log, an event, or an error message.
    public var text: Redacted<String>?
    public var key: String?
    public var url: PageURL?
    /// Viewport X in CSS pixels, for `mouseClick` and `mouseScroll`.
    public var x: Double?
    /// Viewport Y in CSS pixels, for `mouseClick` and `mouseScroll`.
    public var y: Double?
    /// Vertical wheel distance in CSS pixels, for `mouseScroll`. Positive scrolls toward the end of the page.
    public var deltaY: Double?
    public var timeoutMs: Int?

    public init(session: SessionID, owner: ControlOwner, action: HumanAction, tab: TabID? = nil) {
        self.session = session
        self.owner = owner
        self.action = action
        self.tab = tab
    }

    /// Checks that the action has what it needs and nothing that belongs to another action.
    @discardableResult
    public func validated() throws(ABError) -> Self {
        let required = requiredFields
        let present = presentFields
        if let missing = required.subtracting(present).min() {
            throw ABError(.invalidArguments, "the human action \(action.rawValue) requires \(missing)")
        }
        // `press` may name a target to focus first, and every action may name the tab it runs in.
        let allowed = required.union(action == .press ? ["target", "tab"] : ["tab"])
        if let surplus = present.subtracting(allowed).min() {
            throw ABError(.invalidArguments, "the human action \(action.rawValue) takes no \(surplus)")
        }
        try validateCoordinates()
        return self
    }

    /// A click needs a finite point inside the viewport quadrant; a wheel turn needs finite numbers.
    private func validateCoordinates() throws(ABError) {
        let fields = [("x", x), ("y", y), ("deltaY", deltaY)]
        for (name, value) in fields {
            guard let value else { continue }
            guard value.isFinite else {
                throw ABError(.invalidArguments, "the human action \(action.rawValue) needs a finite \(name)")
            }
            if action == .mouseClick, value < 0 {
                throw ABError(.invalidArguments, "the human action \(action.rawValue) needs \(name) of 0 or more")
            }
        }
    }

    private var requiredFields: Set<String> {
        switch action {
        case .click: ["target"]
        case .fill, .type: ["target", "text"]
        case .press: ["key"]
        case .navigate: ["url"]
        case .back, .forward, .reload: []
        case .tabSwitch: ["tab"]
        case .mouseClick: ["x", "y"]
        case .mouseScroll: ["x", "y", "deltaY"]
        }
    }

    private var presentFields: Set<String> {
        var fields: Set<String> = []
        if target != nil { fields.insert("target") }
        if text != nil { fields.insert("text") }
        if key != nil { fields.insert("key") }
        if url != nil { fields.insert("url") }
        if tab != nil { fields.insert("tab") }
        if x != nil { fields.insert("x") }
        if y != nil { fields.insert("y") }
        if deltaY != nil { fields.insert("deltaY") }
        return fields
    }

    /// The only form in which a human action is logged or broadcast.
    ///
    /// It holds the kind of action, a ref and a character count. Typed text, key characters, selectors,
    /// URLs and pointer coordinates are never part of it: `human typed 12 chars into @e2 [redacted]`.
    public var redactedSummary: String {
        let place = Self.label(of: target)
        switch action {
        case .click:
            return "human clicked \(place)"
        case .fill, .type:
            return "human typed \(text?.expose().count ?? 0) chars into \(place) [redacted]"
        case .press:
            // A single character is typing, so it is counted and not named.
            guard let key, key.count > 1 else { return "human typed 1 chars into \(place) [redacted]" }
            return "human pressed \(Self.keyLabel(key))"
        case .navigate, .back, .forward, .reload, .tabSwitch, .mouseClick, .mouseScroll:
            return placelessSummary
        }
    }

    /// The summary of an action that names no element.
    private var placelessSummary: String {
        switch action {
        case .navigate: "human navigated [redacted]"
        case .back: "human went back"
        case .forward: "human went forward"
        case .reload: "human reloaded the page"
        case .tabSwitch: "human switched to \(tab?.rawValue ?? "a tab")"
        case .mouseClick: "human clicked viewport"
        case .mouseScroll: "human scrolled viewport"
        case .click, .fill, .type, .press: "human acted on \(Self.label(of: target))"
        }
    }

    /// A ref is shown; any other target could quote page text, so it is not.
    private static func label(of target: ActionTarget?) -> String {
        if case .elementRef(let number) = target { return "@e\(number)" }
        return target == nil ? "the page" : "[selector]"
    }

    private static let namedKeys: Set<String> = [
        "enter", "tab", "escape", "backspace", "delete", "arrowup", "arrowdown", "arrowleft", "arrowright", "home",
        "end", "pageup", "pagedown", "space"
    ]

    /// The name of a navigation or editing key; any other key or combination is not named.
    private static func keyLabel(_ key: String) -> String {
        namedKeys.contains(key.lowercased()) ? key : "a key [redacted]"
    }
}

/// The result of `control.humanInput`, for the person who acted.
public struct HumanInputResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var navigated: Bool
    /// The redacted line that was logged and broadcast for the action.
    public var summary: String

    public init(tab: String, url: String, generation: Int, navigated: Bool, summary: String) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.navigated = navigated
        self.summary = summary
    }
}
