public import ABCore

/// A command sent to the browser.
public struct CDPCommand: Sendable, Equatable, Codable {
    public var id: Int
    public var method: String
    public var params: JSONValue?
    /// Target session for flattened auto-attach. Nil addresses the browser itself.
    public var sessionId: String?

    public init(id: Int, method: String, params: JSONValue? = nil, sessionId: String? = nil) {
        self.id = id
        self.method = method
        self.params = params
        self.sessionId = sessionId
    }
}

/// An unsolicited message from the browser.
public struct CDPEvent: Sendable, Equatable {
    public var method: String
    public var params: JSONValue
    public var sessionId: String?

    public init(method: String, params: JSONValue, sessionId: String? = nil) {
        self.method = method
        self.params = params
        self.sessionId = sessionId
    }
}

public enum CDPError: Error, Sendable, Equatable {
    /// The transport ended. Every pending and future command fails with this.
    case connectionClosed
    /// The browser answered the command with an error object.
    case remote(code: Int, message: String)
    case malformedMessage(reason: String)
}

/// One decoded inbound message.
public enum CDPInbound: Sendable, Equatable {
    case response(id: Int, result: Result<JSONValue, CDPError>)
    case event(CDPEvent)
}

public enum CDPCodec {
    private struct InboundErrorWire: Decodable {
        var code: Int
        var message: String
    }

    private struct InboundWire: Decodable {
        var id: Int?
        var method: String?
        var params: JSONValue?
        var result: JSONValue?
        var error: InboundErrorWire?
        var sessionId: String?
    }

    public static func encode(_ command: CDPCommand) throws(CDPError) -> [UInt8] {
        do {
            return try JSONCoding.encode(command)
        } catch {
            throw .malformedMessage(reason: "cannot encode \(command.method)")
        }
    }

    public static func decode(_ frame: [UInt8]) throws(CDPError) -> CDPInbound {
        let wire: InboundWire
        do {
            wire = try JSONCoding.decode(InboundWire.self, from: frame)
        } catch {
            throw .malformedMessage(reason: "not a CDP message")
        }
        if let id = wire.id {
            if let error = wire.error {
                return .response(id: id, result: .failure(.remote(code: error.code, message: error.message)))
            }
            return .response(id: id, result: .success(wire.result ?? .object([:])))
        }
        guard let method = wire.method else {
            throw .malformedMessage(reason: "message has neither id nor method")
        }
        return .event(CDPEvent(method: method, params: wire.params ?? .object([:]), sessionId: wire.sessionId))
    }
}
