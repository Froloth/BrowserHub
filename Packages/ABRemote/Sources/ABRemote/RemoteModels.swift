public import Foundation

/// The browser backend that runs a handed-off session on the Mac.
public enum RemoteBackend: String, Codable, Sendable {
    case chromium
    case webkit
}

/// Names shown on the other device. Control and format characters are dropped so a name cannot reorder or hide
/// text in a prompt, and the result is capped at ``maxLength`` characters.
public enum RemoteDeviceName {
    public static let maxLength = 64

    public static func sanitized(_ raw: String) -> String {
        let kept = raw.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }
        let trimmed = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
        return String(trimmed.prefix(maxLength))
    }
}

/// A phone that completed pairing. `signingKey` and `keyAgreementKey` are x963 P-256 public keys.
public struct PairedMobileDevice: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var signingKey: Data
    public var keyAgreementKey: Data
    public var pairedAt: Date
    public var lastSeenAt: Date?
    public var revoked: Bool

    public init(
        id: UUID,
        name: String,
        signingKey: Data,
        keyAgreementKey: Data,
        pairedAt: Date,
        lastSeenAt: Date? = nil,
        revoked: Bool = false
    ) {
        self.id = id
        self.name = name
        self.signingKey = signingKey
        self.keyAgreementKey = keyAgreementKey
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
        self.revoked = revoked
    }
}

/// The Mac's list of paired phones. A revoked device stays in the list so its key is refused by name.
public struct RemoteDeviceRegistry: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    public var devices: [PairedMobileDevice]

    public init(version: Int = Self.currentVersion, devices: [PairedMobileDevice] = []) {
        self.version = version
        self.devices = devices
    }

    public func device(id: UUID) -> PairedMobileDevice? {
        devices.first { $0.id == id }
    }

    public func device(signingKey: Data) -> PairedMobileDevice? {
        devices.first { $0.signingKey == signingKey }
    }

    /// Replaces the device with the same `id`, or adds it. The stored name is sanitized.
    public mutating func upsert(_ device: PairedMobileDevice) {
        var stored = device
        stored.name = RemoteDeviceName.sanitized(device.name)
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            devices[index] = stored
        } else {
            devices.append(stored)
        }
    }

    /// Marks the device revoked. Returns `false` when no device has this `id`.
    @discardableResult
    public mutating func revoke(id: UUID) -> Bool {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return false }
        devices[index].revoked = true
        return true
    }

    /// Records a successful connection. Returns `false` when no device has this `id`.
    @discardableResult
    public mutating func markSeen(id: UUID, at date: Date) -> Bool {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return false }
        devices[index].lastSeenAt = date
        return true
    }
}

/// The page viewport in CSS pixels.
public struct ViewportSize: Codable, Sendable, Equatable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// A point as fractions of the viewport, origin top-left. Both values are finite and in `0...1`.
public struct NormalizedPoint: Codable, Sendable, Equatable {
    public let u: Double
    public let v: Double

    /// Clamps each value to `0...1`. Returns `nil` when a value is not finite.
    public init?(u: Double, v: Double) {
        guard u.isFinite, v.isFinite else { return nil }
        self.u = min(max(u, 0), 1)
        self.v = min(max(v, 0), 1)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawU = try container.decode(Double.self, forKey: .u)
        let rawV = try container.decode(Double.self, forKey: .v)
        guard let point = Self(u: rawU, v: rawV) else {
            throw DecodingError.dataCorruptedError(
                forKey: .u, in: container, debugDescription: "A normalized point needs finite values.")
        }
        self = point
    }

    /// The point in viewport pixels. Returns `nil` when the viewport is not finite and positive.
    public func viewportPoint(in viewport: ViewportSize) -> (x: Double, y: Double)? {
        guard viewport.width.isFinite, viewport.height.isFinite, viewport.width > 0, viewport.height > 0 else {
            return nil
        }
        return (x: u * viewport.width, y: v * viewport.height)
    }
}

/// One session that waits for, or is under, the phone's control.
public struct HandoffSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var session: String
    public var backend: RemoteBackend
    public var title: String
    public var state: String
    public var reason: String?
    public var gateKind: String?
    public var tabCount: Int

    public init(
        id: UUID,
        session: String,
        backend: RemoteBackend,
        title: String,
        state: String,
        reason: String? = nil,
        gateKind: String? = nil,
        tabCount: Int
    ) {
        self.id = id
        self.session = session
        self.backend = backend
        self.title = title
        self.state = state
        self.reason = reason
        self.gateKind = gateKind
        self.tabCount = tabCount
    }
}

public struct TabSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var url: String
    public var active: Bool

    public init(id: String, title: String, url: String, active: Bool) {
        self.id = id
        self.title = title
        self.url = url
        self.active = active
    }
}

public enum RemoteNavigation: String, Codable, Sendable {
    case back
    case forward
    case reload
}
