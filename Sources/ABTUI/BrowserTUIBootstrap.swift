public import ABCore
public import TerminalUI

/// Initial browser TUI domain root view built on `TerminalUI`.
public struct BrowserTUIBootstrapView: View, Sendable {
    public let session: SessionID

    public init(session: SessionID) {
        self.session = session
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("agent-browser · \(session.rawValue)")
        }
    }
}
