public import ABCore

/// Version of the client/daemon wire protocol. Bump on any incompatible change.
public enum ProtocolVersion {
    public static let current = 1
}

/// Largest frame accepted on the daemon socket. Larger payloads travel as file paths.
public enum WireLimits {
    public static let maxFrameLength = 16 * 1024 * 1024
}

/// A JSON-RPC 2.0 request. Every request carries an id; notifications are not used by clients.
public struct RPCRequest: Sendable, Equatable, Codable {
    public var jsonrpc: String
    public var id: Int
    public var method: String
    public var params: JSONValue?

    public init(id: Int, method: String, params: JSONValue? = nil) {
        self.jsonrpc = "2.0"
        self.id = id
        self.method = method
        self.params = params
    }
}

/// A JSON-RPC 2.0 response. Exactly one of `result` and `error` is set.
public struct RPCResponse: Sendable, Equatable, Codable {
    public var jsonrpc: String
    /// Nil only when the request could not be parsed far enough to read its id.
    public var id: Int?
    public var result: JSONValue?
    public var error: RPCErrorObject?

    public init(id: Int?, result: JSONValue) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = result
        self.error = nil
    }

    public init(id: Int?, error: ABError) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = nil
        self.error = RPCErrorObject(error)
    }

    /// Returns the result or throws the carried `ABError`.
    public func get() throws(ABError) -> JSONValue {
        if let error { throw error.data }
        guard let result else {
            throw ABError(.internalError, "response has neither result nor error")
        }
        return result
    }
}

/// JSON-RPC error object. `data` always carries the full `ABError`.
public struct RPCErrorObject: Sendable, Equatable, Codable {
    /// JSON-RPC application error range. The meaningful code is `data.code`.
    public static let applicationErrorCode = -32000

    public var code: Int
    public var message: String
    public var data: ABError

    public init(_ error: ABError) {
        self.code = Self.applicationErrorCode
        self.message = error.message
        self.data = error
    }
}

/// Encoding and decoding of one NDJSON line. Frames exclude the trailing newline.
public enum RPCCodec {
    public static func encode(_ message: some Encodable) throws(ABError) -> [UInt8] {
        do {
            return try JSONCoding.encode(message)
        } catch {
            throw ABError(.internalError, "failed to encode message: \(error)")
        }
    }

    public static func decodeRequest(_ frame: [UInt8]) throws(ABError) -> RPCRequest {
        do {
            let request = try JSONCoding.decode(RPCRequest.self, from: frame)
            guard request.jsonrpc == "2.0" else {
                throw ABError(.invalidArguments, "unsupported jsonrpc version")
            }
            return request
        } catch let error as ABError {
            throw error
        } catch {
            throw ABError(.invalidArguments, "malformed request frame")
        }
    }

    public static func decodeResponse(_ frame: [UInt8]) throws(ABError) -> RPCResponse {
        do {
            return try JSONCoding.decode(RPCResponse.self, from: frame)
        } catch {
            throw ABError(.daemonUnreachable, "malformed response frame from daemon")
        }
    }
}
