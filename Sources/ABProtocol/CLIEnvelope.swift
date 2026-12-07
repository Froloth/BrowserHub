public import ABCore

/// The single JSON object printed on stdout by `froloth-browser --json`.
///
/// `v` is the schema major version. Within one major version fields are only added.
public struct CLIEnvelope: Sendable, Equatable, Codable {
    public static let schemaVersion = 1

    public var v: Int
    public var ok: Bool
    public var command: String
    public var data: JSONValue?
    public var error: ABError?

    public init(command: String, data: JSONValue) {
        self.v = Self.schemaVersion
        self.ok = true
        self.command = command
        self.data = data
        self.error = nil
    }

    public init(command: String, error: ABError) {
        self.v = Self.schemaVersion
        self.ok = false
        self.command = command
        self.data = nil
        self.error = error
    }
}
