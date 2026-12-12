/// A value that must never appear in logs, error messages, or debug output.
///
/// Every textual form (`description`, `debugDescription`, `dump`, string interpolation) prints
/// `[REDACTED]`. Only `expose()` returns the wrapped value, so each read of a secret is explicit.
/// The `Codable` form carries the raw value, because the value has to cross the client/daemon socket.
public struct Redacted<Value: Sendable>: Sendable {
    private let value: Value

    public init(_ value: Value) {
        self.value = value
    }

    /// Returns the wrapped value. Call it only where the value is used, never to print it.
    public func expose() -> Value {
        value
    }
}

extension Redacted: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public static var placeholder: String { "[REDACTED]" }

    public var description: String { Self.placeholder }
    public var debugDescription: String { Self.placeholder }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

extension Redacted: Equatable where Value: Equatable {}

extension Redacted: Hashable where Value: Hashable {}

extension Redacted: Codable where Value: Codable {
    public init(from decoder: any Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(Value.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}
