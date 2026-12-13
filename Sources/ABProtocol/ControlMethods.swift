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
    /// Gate currently visible to the human holding this lease.
    public var liveGate: GateInfo?
    /// Whether the `owner` of the request holds the lease. Nil when the request named no owner.
    public var held: Bool?

    public init(
        session: SessionID, state: ControlState, heldBy owner: ControlOwner? = nil, liveGate: GateInfo? = nil
    ) {
        self.liveGate = liveGate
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
    /// A click at a viewport point, for the pixel view. The left button, once, unless the params say more.
    case mouseClick
    /// A turn of the wheel at a viewport point, for the pixel view.
    case mouseScroll
    /// Choosing options of a `<select>` by value or label.
    case select
    /// Text that goes to whatever has the focus in the page, as a paste or an input method sends it.
    case insertText
    /// Moving the pointer to a viewport point without pressing a button.
    case mouseMove
    /// Pressing the left button at one viewport point and releasing it at another.
    case mouseDrag
    /// Opening a tab, on `url` or on a blank page, and making it active.
    case tabNew
    /// Closing `tab`, or the active tab when there is none. The last tab of a session is never closed.
    case tabClose
    /// Pressing the left button at a viewport point and keeping it held, as a hand starts a click or a drag.
    case mouseDown
    /// Moving the pointer to a viewport point with the left button held: one step of a drag as the hand makes it.
    case mouseDragMove
    /// Releasing the left button at a viewport point. After `mouseDown` at the same point it completes a click.
    case mouseUp
}

/// Params of `control.humanInput`: one semantic action of the person who holds the lease.
public struct HumanInputParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var owner: ControlOwner
    public var action: HumanAction
    public var tab: TabID?
    public var target: ActionTarget?
    /// The text of `fill`, `type` and `insertText`. Redacted so it never reaches a log, an event, or an
    /// error message.
    public var text: Redacted<String>?
    public var key: String?
    public var url: PageURL?
    /// Viewport X in CSS pixels, for the pointer actions. Where `mouseDrag` starts.
    public var x: Double?
    /// Viewport Y in CSS pixels, for the pointer actions. Where `mouseDrag` starts. `mouseDown`,
    /// `mouseDragMove` and `mouseUp` take only this point.
    public var y: Double?
    /// Vertical wheel distance in CSS pixels, for `mouseScroll`. Positive scrolls toward the end of the page.
    public var deltaY: Double?
    public var timeoutMs: Int?
    /// The option values or labels of `select`. Never logged or broadcast.
    public var values: [String]?
    /// The button of `mouseClick`. Left when absent.
    public var button: MouseButton?
    /// How often `mouseClick` clicks: 1 or 2. Once when absent.
    public var clickCount: Int?
    /// Viewport X in CSS pixels where `mouseDrag` ends.
    public var toX: Double?
    /// Viewport Y in CSS pixels where `mouseDrag` ends.
    public var toY: Double?

    public init(session: SessionID, owner: ControlOwner, action: HumanAction, tab: TabID? = nil) {
        self.session = session
        self.owner = owner
        self.action = action
        self.tab = tab
    }

    /// The only form in which a human action is logged or broadcast.
    ///
    /// It holds the kind of action, a ref and a character count. Typed text, option values, key characters,
    /// selectors, URLs and pointer coordinates are never part of it: `human typed 12 chars into @e2 [redacted]`.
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
        case .select:
            return "human selected option in \(place) [redacted]"
        case .insertText:
            return "human typed \(text?.expose().count ?? 0) chars into the page [redacted]"
        case .navigate, .back, .forward, .reload, .tabSwitch, .tabNew, .tabClose:
            return navigationSummary
        case .mouseClick, .mouseScroll, .mouseMove, .mouseDrag, .mouseDown, .mouseDragMove, .mouseUp:
            return pointerSummary
        }
    }

    /// The summary of an action that moves between pages or tabs.
    private var navigationSummary: String {
        switch action {
        case .navigate: "human navigated [redacted]"
        case .back: "human went back"
        case .forward: "human went forward"
        case .reload: "human reloaded the page"
        case .tabSwitch: "human switched to \(tab?.rawValue ?? "a tab")"
        case .tabNew: "human opened a tab"
        case .tabClose: "human closed \(tab?.rawValue ?? "the active tab")"
        default: "human acted on \(Self.label(of: target))"
        }
    }

    /// The summary of a pointer action. A viewport point can sit on anything, so no place is named.
    private var pointerSummary: String {
        switch action {
        case .mouseScroll: "human scrolled viewport"
        case .mouseMove: "human moved pointer"
        case .mouseDrag, .mouseDragMove: "human dragged viewport"
        case .mouseDown: "human pressed viewport"
        case .mouseUp: "human released viewport"
        default: "human clicked viewport"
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
