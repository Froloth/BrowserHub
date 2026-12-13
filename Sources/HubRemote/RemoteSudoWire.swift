internal import Foundation

// The JSON of RemoteSudo's IPC socket for `authorize_action` and `consume_action`, as the daemon's IPCSchema
// encodes it. Member order does not matter; dates are ISO 8601 in UTC to whole seconds.

/// One request. Exactly one of `authorizeAction` and `consumeAction` is set, matching `method`.
struct RemoteSudoRequest: Codable, Equatable {
    static let authorizeMethod = "authorize_action"
    static let consumeMethod = "consume_action"

    var id: String
    var method: String
    var authorizeAction: RemoteSudoAuthorizeAction?
    var consumeAction: RemoteSudoConsumeAction?
}

/// The scope of a BrowserHub handoff: a strict, single-use approval that RemoteSudo routes to a paired phone.
enum RemoteSudoScope {
    static let kind = "agent_tool"
    static let subject = "browserhub"
    static let operation = "human_handoff"
    static let risk = "strict"
    static let onBehalfOf = "BrowserHub"
    static let maxUses = 1
    static let ttlSeconds = 60
}

struct RemoteSudoAuthorizeAction: Codable, Equatable {
    var kind = RemoteSudoScope.kind
    var operation = RemoteSudoScope.operation
    var requestedMaxUses = RemoteSudoScope.maxUses
    var risk = RemoteSudoScope.risk
    var requestedTTLSeconds = RemoteSudoScope.ttlSeconds
    var subject = RemoteSudoScope.subject
    var parametersDigest: String
    var onBehalfOf: String? = RemoteSudoScope.onBehalfOf
    var allowRemoteUnlock = true
    var preferRemoteUnlock = true
    var summary: String
}

struct RemoteSudoConsumeAction: Codable, Equatable {
    var kind = RemoteSudoScope.kind
    var leaseId: String
    var operation = RemoteSudoScope.operation
    var subject = RemoteSudoScope.subject
    var parametersDigest: String
}

/// One response. `error` is set when `ok` is false.
struct RemoteSudoResponse: Codable, Equatable {
    var id: String
    var ok: Bool
    var exitCode: Int?
    var events: [RemoteSudoEvent]?
    var actionAuthorized: RemoteSudoActionAuthorized?
    var actionConsumed: RemoteSudoActionConsumed?
    var error: RemoteSudoErrorBody?
}

struct RemoteSudoActionAuthorized: Codable, Equatable {
    var authMethod: String
    var kind: String
    var remainingUses: Int
    var subject: String
    var approvedByDevice: String?
    var parametersDigest: String?
    var leaseId: String
    var operation: String
    var expiresAt: Date
}

struct RemoteSudoActionConsumed: Codable, Equatable {
    var expiresAt: Date?
    var leaseId: String
    var remainingUses: Int
}

struct RemoteSudoErrorBody: Codable, Equatable {
    var error: String
    var message: String?
}

/// An approval event. Only the name is read; the rest is for RemoteSudo's own prompt.
struct RemoteSudoEvent: Codable, Equatable {
    var event: String
}

enum RemoteSudoCoding {
    static func encode(_ request: RemoteSudoRequest) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(request)
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }
}
