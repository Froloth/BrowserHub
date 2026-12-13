internal import ABCore
internal import ABProtocol
internal import ABRemote
internal import CryptoKit
internal import Foundation

/// The daemon's sessions as the phone lists them.
enum RemoteHandoffCatalog {
    static let maxTitleLength = 200

    /// Every running session with its control state, reason, gate and tabs.
    static func handoffs(_ daemon: any RemoteDaemonLink) async throws -> [HandoffSummary] {
        let sessions = try await daemon.call(.sessionList, as: SessionListResult.self).sessions
        var summaries: [HandoffSummary] = []
        for info in sessions where info.state == .running {
            summaries.append(await summary(of: info.id, daemon))
        }
        return summaries
    }

    /// One session. A part the daemon cannot read is left empty instead of hiding the session.
    static func summary(of session: SessionID, _ daemon: any RemoteDaemonLink) async -> HandoffSummary {
        let status = try? await daemon.call(
            .controlStatus, ControlStatusParams(session: session), as: ControlStatusResult.self)
        let tabs = (try? await daemon.call(.tabList, TabListParams(session: session), as: TabListResult.self))?
            .tabs ?? []
        let shown = tabs.first(where: \.active) ?? tabs.first
        let title = shown.map { $0.title.isEmpty ? $0.url : $0.title } ?? session.rawValue
        return HandoffSummary(
            id: stableID(of: session),
            session: session.rawValue,
            backend: .chromium,
            title: String(title.prefix(maxTitleLength)),
            state: status?.state.rawValue ?? "unknown",
            reason: status?.reasonText ?? status?.reason,
            gateKind: status?.gate?.kind.rawValue,
            tabCount: tabs.count)
    }

    static func tabsMessage(_ tabs: [TabInfo]) -> RemoteServerMessage {
        .tabs(
            tabs.map { TabSummary(id: $0.id.rawValue, title: $0.title, url: $0.url, active: $0.active) },
            active: tabs.first(where: \.active)?.id.rawValue)
    }

    /// The same id for a session name on every listing: a version 5 style UUID of its SHA-256.
    static func stableID(of session: SessionID) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("browserhub-handoff:\(session.rawValue)".utf8)).prefix(16))
        bytes[6] = bytes[6] & 0x0F | 0x50
        bytes[8] = bytes[8] & 0x3F | 0x80
        return UUID(
            uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
            ))
    }
}
