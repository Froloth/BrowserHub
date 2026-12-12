public import ABCore
internal import Synchronization

/// Something a tab reports on its own, outside any command: a console message, a finished request, or a
/// JavaScript dialog opening or closing.
public enum PageSignal: Sendable, Equatable {
    case console(ConsoleEntry)
    /// A request that finished or failed. Its sensitive headers are already redacted.
    case network(NetworkRecord)
    case dialogOpened(PendingDialog)
    case dialogClosed
}

/// Hands the signals of every tab of a browser to one receiver, synchronously and in order.
///
/// A tab calls `emit` from its actor while it handles a CDP event, so the receiver must not block; the
/// daemon's receiver only appends to an `AsyncStream`.
public final class PageSignalRelay: Sendable {
    public typealias Receiver = @Sendable (TabID, PageSignal) -> Void

    private let receiver = Mutex<Receiver?>(nil)

    public init() {}

    /// Replaces the receiver. Nil stops delivery.
    public func connect(_ newReceiver: Receiver?) {
        receiver.withLock { $0 = newReceiver }
    }

    func emit(_ signal: PageSignal, from tab: TabID) {
        let current = receiver.withLock { $0 }
        current?(tab, signal)
    }
}

/// Network, console, interception, and emulation state of one tab. See `BrowserPage+Telemetry` and
/// `BrowserPage+InterceptionAndEmulation`.
struct PageTelemetry {
    var network = TelemetryRing<NetworkRecord>(capacity: TelemetryLimits.networkRecords)
    var console = TelemetryRing<ConsoleEntry>(capacity: TelemetryLimits.consoleEntries)
    /// `requestWillBeSentExtraInfo` headers that arrived before their request, by request id.
    var earlyRequestHeaders: [String: [HTTPHeader]] = [:]
    var routes = RouteTable()
    /// True while `Fetch` interception is enabled on the tab's session.
    var fetchEnabled = false
    /// Checked for document requests while interception is enabled.
    var requestPolicy = PolicyEngine.permissive
    var emulation = EmulationState()
}
