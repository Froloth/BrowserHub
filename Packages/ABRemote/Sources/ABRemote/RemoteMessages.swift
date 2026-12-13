public import Foundation

/// What the phone sends inside the encrypted channel.
///
/// The JSON form is the one Swift synthesizes for enums (SE-0295): `{"tap":{"_0":{"u":0.5,"v":0.5},"count":2}}`,
/// and `{"heartbeat":{}}` for a case without values.
public enum RemoteClientMessage: Codable, Sendable, Equatable {
    case hello(deviceID: UUID, appVersion: String)
    case listHandoffs
    case takeControl(session: String)
    case handBack(session: String)
    case pointerDown(NormalizedPoint)
    case pointerMove(NormalizedPoint)
    case pointerUp(NormalizedPoint)
    case tap(NormalizedPoint, count: Int)
    case scroll(NormalizedPoint, deltaY: Double)
    case insertText(String)
    case key(String)
    case navigate(RemoteNavigation)
    case openURL(String)
    case listTabs
    case switchTab(String)
    case frameAck(sequence: Int)
    case heartbeat
}

/// A client message with the sequence number that `inputResult` and `error` answer.
public struct RemoteClientEnvelope: Codable, Sendable, Equatable {
    public var seq: UInt64
    public var message: RemoteClientMessage

    public init(seq: UInt64, message: RemoteClientMessage) {
        self.seq = seq
        self.message = message
    }
}

/// What the Mac sends inside the encrypted channel. JSON form as for ``RemoteClientMessage``; `jpeg` is base64.
public enum RemoteServerMessage: Codable, Sendable, Equatable {
    case welcome(macName: String, requiresRemoteSudo: Bool)
    case handoffs([HandoffSummary])
    case approvalPending(session: String, summary: String, expiresAt: Date)
    case controlState(session: String, phase: String, detail: String?)
    case frame(sequence: Int, jpeg: Data, pixelWidth: Int, pixelHeight: Int, viewport: ViewportSize)
    case tabs([TabSummary], active: String?)
    case pageState(
        session: String,
        url: String,
        title: String,
        gateKind: String?,
        gateMarker: String?,
        tabCount: Int
    )
    case inputResult(seq: UInt64, summary: String)
    case error(seq: UInt64?, code: String, message: String)
    case heartbeat
}

/// The one JSON configuration for every wire message, so the Mac and the phone cannot drift apart: sorted keys,
/// `Date` as seconds since the reference date and `Data` as base64 (the Foundation defaults).
public enum RemoteWireCoder {
    public static func encode(_ message: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(message)
    }

    public static func decode<Message: Decodable>(_ type: Message.Type, from data: Data) throws -> Message {
        try JSONDecoder().decode(type, from: data)
    }
}
