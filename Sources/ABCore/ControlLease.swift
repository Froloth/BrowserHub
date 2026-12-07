/// What kind of gate a page puts in front of its content.
public enum GateKind: String, Sendable, Codable, CaseIterable {
    /// A CAPTCHA or anti-bot challenge. Only a person may answer it.
    case captcha
    /// A sign-in step a person has to complete, such as a passkey prompt.
    case auth
}

/// A gate found on a page. It names what was seen, never the content of the page.
public struct GateInfo: Sendable, Equatable, Codable {
    public var kind: GateKind
    /// The signal that matched, for example `data-ab-gate` or `frame:challenges.cloudflare.com`.
    public var marker: String
    public var tab: TabID?

    public init(kind: GateKind, marker: String, tab: TabID? = nil) {
        self.kind = kind
        self.marker = marker
        self.tab = tab
    }
}

/// Why control of a session is offered to a person.
public enum ControlReason: Sendable, Equatable {
    /// The agent asked (`request-human`), optionally saying why.
    case agentRequested(String?)
    /// The daemon found a gate on the page.
    case gateDetected(GateInfo)
    /// A person asked (`takeover`).
    case humanRequested

    /// A stable name of the case, for the wire.
    public var name: String {
        switch self {
        case .agentRequested: "agentRequested"
        case .gateDetected: "gateDetected"
        case .humanRequested: "humanRequested"
        }
    }
}

/// Who holds a session while a person controls it. The token is chosen by the client that takes over
/// and must be shown again to act and to hand back.
public struct ControlOwner: Sendable, Hashable, Codable, CustomStringConvertible {
    public static let maxLength = 64
    /// The owner the CLI uses when none is named, so `takeover` and `handback` in two processes match.
    public static let cli = Self(unchecked: "cli")

    public let ownerToken: String

    public var description: String { ownerToken }

    /// 1 to 64 characters of `A-Z a-z 0-9 . _ -`.
    public init(_ ownerToken: String) throws(ABError) {
        let isValid = (1...Self.maxLength).contains(ownerToken.utf8.count)
            && ownerToken.utf8.allSatisfy(Self.isAllowed)
        guard isValid else {
            throw ABError(
                .invalidArguments, "invalid control owner",
                hint: "an owner is 1 to 64 characters of letters, digits, dot, underscore, or hyphen")
        }
        self.ownerToken = ownerToken
    }

    private init(unchecked ownerToken: String) {
        self.ownerToken = ownerToken
    }

    public init(from decoder: any Decoder) throws {
        try self.init(try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(ownerToken)
    }

    private static func isAllowed(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"):
            true
        default:
            false
        }
    }
}

/// Who controls a session.
public enum ControlState: Sendable, Equatable {
    case agentControl
    /// Control is offered to a person; nobody has taken it yet.
    case handoffRequested(ControlReason)
    /// A person controls the session. `preTakeoverURL` is where the active tab was when they took over.
    case humanControl(owner: ControlOwner, preTakeoverURL: String)

    /// True when `owner` holds the lease.
    public func isHeld(by owner: ControlOwner) -> Bool {
        if case .humanControl(let current, _) = self { return current == owner }
        return false
    }

    /// A stable name of the case, for the wire.
    public var name: ControlStateName {
        switch self {
        case .agentControl: .agentControl
        case .handoffRequested: .handoffRequested
        case .humanControl: .humanControl
        }
    }
}

public enum ControlStateName: String, Sendable, Codable, CaseIterable {
    case agentControl
    case handoffRequested
    case humanControl
}

/// What a command of a client that does not hold the lease may do right now.
public enum ControlAdmission: Sendable, Equatable {
    case proceed
    /// A person holds the session: wait for it to come back, then fail with `human_required`.
    case waitForAgent
    /// A gate is waiting for a person: acting on the page is refused at once.
    case refuse(GateInfo)
}

/// What `ControlLease.release` ended.
public struct ControlRelease: Sendable, Equatable {
    /// Where the active tab was at takeover. Nil when only a request was withdrawn.
    public var preTakeoverURL: String?
    /// True when a lease was taken from its owner with `force`.
    public var forced: Bool

    public init(preTakeoverURL: String?, forced: Bool) {
        self.preTakeoverURL = preTakeoverURL
        self.forced = forced
    }
}

/// The control lease of one session: a pure state machine.
///
/// ```
/// AgentControl ──request(reason)──▶ HandoffRequested ──accept(owner)──▶ HumanControl ──release──▶ AgentControl
/// ```
///
/// The lease decides nothing about time. Callers that wait re-read `state` after every suspension.
public struct ControlLease: Sendable, Equatable {
    public private(set) var state: ControlState = .agentControl

    public init() {}

    public var isHumanControlled: Bool {
        if case .humanControl = state { return true }
        return false
    }

    /// The gate that is waiting for a person, when one is.
    public var pendingGate: GateInfo? {
        if case .handoffRequested(.gateDetected(let gate)) = state { return gate }
        return nil
    }

    /// Offers control to a person. Returns true when the state changed.
    ///
    /// A request that is already waiting keeps its reason, except that a detected gate replaces a
    /// weaker reason: a gate also stops the agent from acting on the page. During `HumanControl` the
    /// request changes nothing.
    @discardableResult
    public mutating func request(_ reason: ControlReason) -> Bool {
        switch state {
        case .agentControl:
            state = .handoffRequested(reason)
            return true
        case .handoffRequested(let current):
            guard case .gateDetected = reason, current != reason else { return false }
            if case .gateDetected = current { return false }
            state = .handoffRequested(reason)
            return true
        case .humanControl:
            return false
        }
    }

    /// Gives the offered control to `owner`. Returns false when `owner` already holds it.
    @discardableResult
    public mutating func accept(owner: ControlOwner, preTakeoverURL: String) throws(ABError) -> Bool {
        switch state {
        case .agentControl:
            throw ABError(.internalError, "control was not offered before it was accepted")
        case .handoffRequested:
            state = .humanControl(owner: owner, preTakeoverURL: preTakeoverURL)
            return true
        case .humanControl(let current, _):
            guard current == owner else { throw Self.heldByAnother() }
            return false
        }
    }

    /// A person takes control: offers it on their own behalf when nobody did, then accepts it.
    @discardableResult
    public mutating func takeOver(owner: ControlOwner, preTakeoverURL: String) throws(ABError) -> Bool {
        if case .agentControl = state {
            request(.humanRequested)
        }
        return try accept(owner: owner, preTakeoverURL: preTakeoverURL)
    }

    /// Returns control to the agent.
    ///
    /// The owner of the lease releases it by naming itself. `force` releases a lease whoever holds it,
    /// which is how a lease left behind by a client that went away is recovered. A request nobody
    /// accepted is withdrawn by anyone. Releasing in `AgentControl` is an error.
    public mutating func release(owner: ControlOwner?, force: Bool = false) throws(ABError) -> ControlRelease {
        switch state {
        case .agentControl:
            throw ABError(
                .invalidArguments, "the agent already controls the session",
                hint: "run `froloth-browser takeover` first")
        case .handoffRequested:
            state = .agentControl
            return ControlRelease(preTakeoverURL: nil, forced: false)
        case let .humanControl(current, preTakeoverURL):
            guard force || current == owner else { throw Self.heldByAnother() }
            state = .agentControl
            return ControlRelease(preTakeoverURL: preTakeoverURL, forced: current != owner)
        }
    }

    /// Withdraws a request for a gate that is no longer on the page. Returns true when the state changed.
    @discardableResult
    public mutating func gateCleared() -> Bool {
        guard pendingGate != nil else { return false }
        state = .agentControl
        return true
    }

    /// True when `owner` holds the lease.
    public func isHeld(by owner: ControlOwner) -> Bool {
        state.isHeld(by: owner)
    }

    /// What a command of a client that does not hold the lease may do.
    ///
    /// - Parameters:
    ///   - isMutating: The command changes browser state.
    ///   - actsOnPage: The command acts inside the page (click, fill, type, press, eval, upload), which is
    ///     what a pending gate forbids. Navigating away from a gate stays possible.
    public func admission(isMutating: Bool, actsOnPage: Bool) -> ControlAdmission {
        guard isMutating else { return .proceed }
        switch state {
        case .agentControl:
            return .proceed
        case .handoffRequested(.gateDetected(let gate)):
            return actsOnPage ? .refuse(gate) : .proceed
        case .handoffRequested:
            return .proceed
        case .humanControl:
            return .waitForAgent
        }
    }

    /// The error of a command that found a person in control, or a gate that waits for one.
    public static func humanRequired(_ state: ControlState, session: SessionID) -> ABError {
        var details: [String: JSONValue] = [
            "session": .string(session.rawValue), "control": .string(state.name.rawValue)
        ]
        switch state {
        case .handoffRequested(.gateDetected(let gate)):
            details["gate"] = .string(gate.kind.rawValue)
            details["marker"] = .string(gate.marker)
            return ABError(
                .humanRequired, "a \(gate.kind.rawValue) gate needs a person; the agent is paused",
                hint: "ask a person to run `froloth-browser takeover`, " +
                    "then run `froloth-browser wait --for human-done`",
                details: details)
        default:
            return ABError(
                .humanRequired, "a person controls session \(session)",
                hint: "wait with `froloth-browser wait --for human-done`, or ask for `froloth-browser handback`",
                retryable: true, details: details)
        }
    }

    private static func heldByAnother() -> ABError {
        ABError(
            .humanRequired, "another owner holds the control lease",
            hint: "hand back with the owner that took over, or recover with `froloth-browser handback --force`")
    }
}
