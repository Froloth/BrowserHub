public import Foundation

public enum RemotePairingOfferError: Error, Equatable, Sendable {
    case invalidScheme
    case invalidHost
    case unsupportedVersion
    case missingParameter(RemotePairingOffer.Parameter)
    case invalidParameter(RemotePairingOffer.Parameter)
}

/// What the Mac shows as a QR code to start pairing.
///
/// The deep link is `browserhub://pair?v=1&o=<uuid>&n=<macName>&k=<signing key>&g=<key agreement key>`
/// `&s=<pairing secret>&h=<host1,host2>&p=<port>&e=<unix seconds>`. Keys and the secret are base64url without
/// padding. The link carries `expiresAt` in whole seconds.
public struct RemotePairingOffer: Codable, Sendable, Equatable {
    /// The query parameters of the deep link. The raw value is the parameter name.
    public enum Parameter: String, Sendable, CaseIterable {
        case version = "v"
        case offerID = "o"
        case macName = "n"
        case macSigningKey = "k"
        case macKeyAgreementKey = "g"
        case pairingSecret = "s"
        case hosts = "h"
        case port = "p"
        case expiresAt = "e"
    }

    public static let currentVersion = 1
    public static let scheme = "browserhub"
    public static let host = "pair"

    public var version: Int
    public var offerID: UUID
    public var macName: String
    /// The Mac's x963 P-256 signing key. The phone pins it for every later connection.
    public var macSigningKey: Data
    /// The Mac's x963 P-256 key agreement key. Pairing derives the confirmation code from it.
    public var macKeyAgreementKey: Data
    /// 32 random bytes that only a device that saw the QR code knows.
    public var pairingSecret: Data
    public var hosts: [String]
    public var port: UInt16
    public var expiresAt: Date

    public init(
        version: Int = Self.currentVersion,
        offerID: UUID,
        macName: String,
        macSigningKey: Data,
        macKeyAgreementKey: Data,
        pairingSecret: Data,
        hosts: [String],
        port: UInt16,
        expiresAt: Date
    ) {
        self.version = version
        self.offerID = offerID
        self.macName = macName
        self.macSigningKey = macSigningKey
        self.macKeyAgreementKey = macKeyAgreementKey
        self.pairingSecret = pairingSecret
        self.hosts = hosts
        self.port = port
        self.expiresAt = expiresAt
    }

    /// Reads and validates a scanned deep link. It does not compare `expiresAt` with the clock: call
    /// ``isExpired(at:)`` for that. `macName` is sanitized like a device name.
    public init(deepLinkURL url: URL) throws {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == Self.scheme
        else { throw RemotePairingOfferError.invalidScheme }
        guard components.host?.lowercased() == Self.host else { throw RemotePairingOfferError.invalidHost }
        let query = try DeepLinkQuery(components.queryItems ?? [])

        guard try query.string(.version) == String(Self.currentVersion) else {
            throw RemotePairingOfferError.unsupportedVersion
        }
        guard let id = UUID(uuidString: try query.string(.offerID)) else {
            throw RemotePairingOfferError.invalidParameter(.offerID)
        }
        guard let portNumber = UInt16(try query.string(.port)) else {
            throw RemotePairingOfferError.invalidParameter(.port)
        }
        guard let expiry = Int64(try query.string(.expiresAt)), expiry > 0 else {
            throw RemotePairingOfferError.invalidParameter(.expiresAt)
        }
        self.init(
            offerID: id,
            macName: RemoteDeviceName.sanitized(try query.string(.macName)),
            macSigningKey: try query.data(.macSigningKey),
            macKeyAgreementKey: try query.data(.macKeyAgreementKey),
            pairingSecret: try query.data(.pairingSecret),
            hosts: try query.string(.hosts).components(separatedBy: ","),
            port: portNumber,
            expiresAt: Date(timeIntervalSince1970: TimeInterval(expiry))
        )
        try validate()
    }

    /// Checks the version, name, both keys, the secret length, the hosts and the port.
    public func validate() throws {
        guard version == Self.currentVersion else { throw RemotePairingOfferError.unsupportedVersion }
        guard !macName.isEmpty else { throw RemotePairingOfferError.invalidParameter(.macName) }
        guard RemoteCrypto.isValidSigningKey(macSigningKey) else {
            throw RemotePairingOfferError.invalidParameter(.macSigningKey)
        }
        guard RemoteCrypto.isValidKeyAgreementKey(macKeyAgreementKey) else {
            throw RemotePairingOfferError.invalidParameter(.macKeyAgreementKey)
        }
        guard pairingSecret.count == RemoteCrypto.pairingSecretLength else {
            throw RemotePairingOfferError.invalidParameter(.pairingSecret)
        }
        guard !hosts.isEmpty, hosts.allSatisfy(Self.isValidHost) else {
            throw RemotePairingOfferError.invalidParameter(.hosts)
        }
        guard port != 0 else { throw RemotePairingOfferError.invalidParameter(.port) }
    }

    public func deepLinkURL() -> URL {
        let seconds = Int64(exactly: expiresAt.timeIntervalSince1970.rounded(.down)) ?? 0
        let values: [(Parameter, String)] = [
            (.version, String(version)),
            (.offerID, offerID.uuidString),
            (.macName, macName),
            (.macSigningKey, macSigningKey.base64URLEncodedString()),
            (.macKeyAgreementKey, macKeyAgreementKey.base64URLEncodedString()),
            (.pairingSecret, pairingSecret.base64URLEncodedString()),
            (.hosts, hosts.joined(separator: ",")),
            (.port, String(port)),
            (.expiresAt, String(seconds))
        ]
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        components.queryItems = values.map { URLQueryItem(name: $0.0.rawValue, value: $0.1) }
        // URLComponents leaves "+" as it is, and form decoders read it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else {
            preconditionFailure("A fixed scheme and host with query items always form a URL.")
        }
        return url
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        now >= expiresAt
    }

    /// A host name or an IP address literal: not empty, at most 255 characters, no separator or space.
    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 255 else { return false }
        return host.unicodeScalars.allSatisfy { scalar in
            scalar != "," && scalar.isASCII && !scalar.properties.isWhitespace
                && scalar.properties.generalCategory != .control
        }
    }
}

/// The query of a pairing deep link. A repeated parameter is refused, so two readers cannot pick different values.
private struct DeepLinkQuery {
    private var values: [RemotePairingOffer.Parameter: String] = [:]

    init(_ items: [URLQueryItem]) throws {
        for item in items {
            guard let parameter = RemotePairingOffer.Parameter(rawValue: item.name) else { continue }
            guard values.updateValue(item.value ?? "", forKey: parameter) == nil else {
                throw RemotePairingOfferError.invalidParameter(parameter)
            }
        }
    }

    func string(_ parameter: RemotePairingOffer.Parameter) throws -> String {
        guard let value = values[parameter], !value.isEmpty else {
            throw RemotePairingOfferError.missingParameter(parameter)
        }
        return value
    }

    func data(_ parameter: RemotePairingOffer.Parameter) throws -> Data {
        guard let data = Data(base64URLEncoded: try string(parameter)) else {
            throw RemotePairingOfferError.invalidParameter(parameter)
        }
        return data
    }
}

extension Data {
    /// Base64 with the URL-safe alphabet and no padding (RFC 4648 section 5).
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLEncoded text: String) {
        let allowed = text.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x5F
        }
        guard allowed else { return nil }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}
