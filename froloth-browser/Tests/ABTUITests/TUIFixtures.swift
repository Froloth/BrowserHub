import ABCore
import ABProtocol
import ABTUI
import Foundation
import Synchronization
import TerminalUI

/// The seven states the TUI is tested in.
enum TUIScenario: String, CaseIterable, Sendable {
    /// The first load is under way: no tabs, no tree.
    case idle
    /// A page with an interactive tree, watched while the agent drives.
    case populated
    /// A gate was found and a person was asked for.
    case gate
    /// The person at this TUI holds the lease and edits a password field.
    case humanControl
    /// The Level 2 pixel view with a frame.
    case pixel
    /// The page as readable text, watched while the agent drives.
    case reader
    /// The daemon is gone.
    case disconnected
}

enum TUIFixtures {
    /// A secret no rendered cell and no output byte may ever show.
    static let secret = "hunter2-S3cret"
    static let sizes = [TerminalSize(width: 120, height: 40), TerminalSize(width: 80, height: 24)]
    static let owner = ControlOwner.cli

    static let loginURL = "https://shop.example/login"

    static func loginSnapshot() -> Snapshot {
        Snapshot(
            tab: "t1", url: loginURL, title: "Sign in", generation: 3,
            nodes: [
                SnapshotNode(
                    role: "main",
                    children: [
                        SnapshotNode(role: "heading", name: "Sign in", level: 1),
                        SnapshotNode(role: "textbox", name: "Email", value: "ada@example.test", ref: .element(1)),
                        SnapshotNode(
                            role: "textbox", name: "Password", states: [TreeRow.protectedState], ref: .element(2)),
                        SnapshotNode(role: "checkbox", name: "Remember me", states: ["checked"], ref: .element(3)),
                        SnapshotNode(role: "button", name: "Sign in", ref: .element(4)),
                        SnapshotNode(role: "link", name: "Forgot password?", ref: .element(5))
                    ])
            ])
    }

    static func tabs() -> [TabInfo] {
        [
            TabInfo(id: .first, url: loginURL, title: "Sign in", active: true),
            TabInfo(id: tab(2), url: "https://docs.example/guide", title: "Guide", active: false)
        ]
    }

    static func tab(_ number: Int) -> TabID {
        (try? TabID(number: number)) ?? .first
    }

    /// A screencast answer with a frame of `width` by `height` pixels for a viewport twice that wide.
    /// The bytes only have to be the same bytes later; nothing decodes them.
    static func screencast(sequence: Int = 1, width: Int = 400, height: Int = 300) -> ScreencastResult {
        var result = ScreencastResult(tab: .first, active: true, sequence: sequence)
        result.imageBase64 = Data([0x89, 0x50, 0x4E, 0x47, UInt8(truncatingIfNeeded: sequence)]).base64EncodedString()
        result.pixelWidth = width
        result.pixelHeight = height
        result.viewportWidth = Double(width * 2)
        result.viewportHeight = Double(height * 2)
        return result
    }

    static func event(_ kind: SessionEventKind, seq: UInt64 = 1, text: String? = nil) -> SessionEvent {
        var event = SessionEvent(kind, session: .default, tab: .first)
        event.seq = seq
        event.timestampMs = 1_700_000_000_000 + Int64(seq) * 1000
        event.text = text
        return event
    }

    static func state(_ scenario: TUIScenario) -> BrowserTUIState {
        var state = BrowserTUIState(session: .default)
        guard scenario != .idle else { return state }
        state.connection = .connected
        state.headless = true
        state.apply(tabs: tabs())
        state.apply(snapshot: loginSnapshot())
        _ = state.apply(event: event(.actionCompleted, seq: 1, text: "page.click"))
        state.seed(
            console: [ConsoleEntry(level: .warning, source: .console, text: "slow script", timestampMs: 1)],
            network: [NetworkRecord(requestId: "1", url: loginURL, method: "GET", timestampMs: 1)])
        switch scenario {
        case .idle, .populated:
            break
        case .gate:
            var requested = event(.controlRequested, seq: 2, text: "gateDetected: captcha")
            requested.gate = GateInfo(kind: .captcha, marker: "data-ab-gate", tab: .first)
            _ = state.apply(event: requested)
        case .humanControl:
            takeControl(of: &state)
            state.focusedRowID = "@e2"
            _ = state.activateFocusedRow()
        case .pixel:
            takeControl(of: &state)
            _ = state.admit(.setMode(.pixel))
            state.apply(screencast: screencast())
        case .disconnected:
            state.apply(failure: ABError(.daemonUnreachable, "the daemon is not running"))
        case .reader:
            _ = state.admit(.setMode(.reader))
        }
        return state
    }

    static func takeControl(of state: inout BrowserTUIState) {
        var status = ControlStatusResult(session: .default, state: .agentControl)
        status.state = .humanControl
        status.held = true
        state.apply(control: status)
    }
}

/// Collects the intents the views send, in order.
final class IntentRecorder: Sendable {
    private let recorded = Mutex<[BrowserTUIIntent]>([])

    var driver: BrowserTUIDriver {
        BrowserTUIDriver(dispatch: { [self] intent in recorded.withLock { $0.append(intent) } }, watch: {})
    }

    var intents: [BrowserTUIIntent] {
        recorded.withLock { $0 }
    }
}

/// A started scene of one scenario, with its store and the intents it sent.
struct TUIScene: Sendable {
    let store: ObservableStore<BrowserTUIState>
    let recorder: IntentRecorder
    let renderer: TestRenderer

    static func start(_ scenario: TUIScenario, size: TerminalSize) async -> Self {
        await start(TUIFixtures.state(scenario), size: size)
    }

    static func start(_ state: BrowserTUIState, size: TerminalSize = TUIFixtures.sizes[0]) async -> Self {
        let model = ObservableStore(state)
        let intents = IntentRecorder()
        let view = BrowserTUIView(store: model, driver: intents.driver)
        return Self(store: model, recorder: intents, renderer: await TestRenderer.start(view, size: size))
    }
}
