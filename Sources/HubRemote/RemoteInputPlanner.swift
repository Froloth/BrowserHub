internal import ABCore
internal import ABProtocol
internal import ABRemote

/// Why the bridge refused a phone's message before it reached the daemon.
enum RemoteBridgeError: Error, Equatable {
    case approvalDenied
    case notControlling
    case noFrame
    case invalidURL
    case invalidTab
    case invalidSession
    case invalidInput

    var code: String {
        switch self {
        case .approvalDenied: "approval_denied"
        case .notControlling: "not_controlling"
        case .noFrame: "no_frame"
        case .invalidURL: "invalid_url"
        case .invalidTab: "invalid_tab"
        case .invalidSession: "invalid_session"
        case .invalidInput: "invalid_input"
        }
    }

    var message: String {
        switch self {
        case .approvalDenied: "RemoteSudo did not approve the handoff"
        case .notControlling: "this phone does not control that session"
        case .noFrame: "no frame of the page yet; wait for the first frame"
        case .invalidURL: "the URL is not valid"
        case .invalidTab: "the tab id is not valid"
        case .invalidSession: "the session name is not valid"
        case .invalidInput: "the input values are not valid"
        }
    }
}

/// Where the phone's pointer is, as the daemon needs it: CSS pixels of the page viewport.
struct RemotePointerState: Sendable, Equatable {
    var viewport: ViewportSize?
    var buttonHeld = false
    var lastPoint: (x: Double, y: Double)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.viewport == rhs.viewport && lhs.buttonHeld == rhs.buttonHeld
            && lhs.lastPoint?.x == rhs.lastPoint?.x && lhs.lastPoint?.y == rhs.lastPoint?.y
    }
}

/// Turns a phone's input message into one `control.humanInput` request of the owner that holds the lease.
///
/// Points arrive as fractions of the frame and leave as viewport CSS pixels. A move with the button held is a
/// drag step, so a press, moves and a release make a drag the page sees as a hand's.
enum RemoteInputPlanner {
    /// The request for `message`, or nil when the message is not page input.
    static func humanInput(
        for message: RemoteClientMessage, session: SessionID, owner: ControlOwner, pointer: RemotePointerState
    ) throws(RemoteBridgeError) -> HumanInputParams? {
        var params = HumanInputParams(session: session, owner: owner, action: .mouseClick)
        if try pointerInput(message, pointer: pointer, into: &params) { return params }
        if try pageInput(message, into: &params) { return params }
        return nil
    }

    private static func pointerInput(
        _ message: RemoteClientMessage, pointer: RemotePointerState, into params: inout HumanInputParams
    ) throws(RemoteBridgeError) -> Bool {
        let point: NormalizedPoint
        switch message {
        case let .tap(tapped, count):
            point = tapped
            params.action = .mouseClick
            params.clickCount = min(max(count, 1), 2)
        case .pointerDown(let pressed):
            point = pressed
            params.action = .mouseDown
        case .pointerMove(let moved):
            point = moved
            params.action = pointer.buttonHeld ? .mouseDragMove : .mouseMove
        case .pointerUp(let released):
            point = released
            params.action = .mouseUp
        case let .scroll(scrolled, deltaY):
            guard deltaY.isFinite else { throw .invalidInput }
            point = scrolled
            params.action = .mouseScroll
            params.deltaY = deltaY
        default:
            return false
        }
        guard let viewport = pointer.viewport, let location = point.viewportPoint(in: viewport) else {
            throw .noFrame
        }
        params.x = location.x
        params.y = location.y
        return true
    }

    private static func pageInput(
        _ message: RemoteClientMessage, into params: inout HumanInputParams
    ) throws(RemoteBridgeError) -> Bool {
        switch message {
        case .insertText(let text):
            params.action = .insertText
            params.text = Redacted(text)
        case .key(let key):
            params.action = .press
            params.key = key
        case .navigate(let navigation):
            params.action = HumanAction(rawValue: navigation.rawValue) ?? .reload
        case .openURL(let text):
            params.action = .navigate
            guard let url = try? PageURL(parsing: text) else { throw .invalidURL }
            params.url = url
        case .switchTab(let id):
            params.action = .tabSwitch
            guard let tab = try? TabID(parsing: id) else { throw .invalidTab }
            params.tab = tab
        default:
            return false
        }
        return true
    }
}

/// Client messages waiting for the daemon, in arrival order. A pointer move replaces a move still waiting at
/// the end of the queue, so a slow daemon gets the latest position instead of a backlog.
struct RemoteInputBuffer: Sendable {
    private(set) var pending: [RemoteClientEnvelope] = []

    mutating func append(_ envelope: RemoteClientEnvelope) {
        if case .pointerMove = envelope.message, let last = pending.last, case .pointerMove = last.message {
            pending[pending.count - 1] = envelope
        } else {
            pending.append(envelope)
        }
    }

    mutating func next() -> RemoteClientEnvelope? {
        pending.isEmpty ? nil : pending.removeFirst()
    }

    mutating func removeAll() {
        pending.removeAll()
    }
}

/// The ``RemoteInputBuffer`` of one connection, read by one worker task.
actor RemoteInputQueue {
    private var buffer = RemoteInputBuffer()
    private var waiter: CheckedContinuation<RemoteClientEnvelope?, Never>?
    private var finished = false

    func push(_ envelope: RemoteClientEnvelope) {
        guard !finished else { return }
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: envelope)
        } else {
            buffer.append(envelope)
        }
    }

    /// Drops what is still waiting: the phone that sent it is gone.
    func finish() {
        finished = true
        buffer.removeAll()
        waiter?.resume(returning: nil)
        waiter = nil
    }

    /// The next message, or nil after ``finish()``.
    func next() async -> RemoteClientEnvelope? {
        if let envelope = buffer.next() { return envelope }
        if finished { return nil }
        return await withCheckedContinuation { waiter = $0 }
    }
}
