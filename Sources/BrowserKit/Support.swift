// Moved from mac-pilot 6965390 mac-cu-src/Support.swift and Browser.swift (see THIRD_PARTY_NOTICES.md).
import Foundation

/// The error every BrowserKit call throws. Callers branch on `kind`; `message` is the text the tool shows.
public struct BrowserError: Error, Equatable, CustomStringConvertible {
    public enum Kind: String, Sendable {
        /// The request is missing an argument or names an unknown action.
        case invalidRequest
        /// BrowserKit refused before sending input or connecting (covered element, foreign endpoint).
        case refused
        /// The selected tab is gone; use tabs, open or select_tab.
        case missingTab
        /// The engine is not available in this build or this host.
        case unsupported
        /// The browser could not be started, reached or stopped.
        case browser
        /// The page threw a JavaScript error.
        case javascript
        /// The page did not become ready in time.
        case timeout
        /// Another session holds the engine and the wait ran out.
        case busy
    }
    public let kind: Kind
    public let message: String
    /// Input that the action had already sent when it stopped (for example "clicked element 1"); empty when it sent none.
    public var sent: [String] = []
    /// The engine's error code, such as "stale_ref" or "human_required", when a hosted engine gave one.
    public var code: String?
    public init(_ kind: Kind, _ message: String, sent: [String] = [], code: String? = nil) {
        (self.kind, self.message, self.sent, self.code) = (kind, message, sent, code)
    }
    public var description: String { message }
}

extension Dictionary where Key == String, Value == Any {
    func str(_ key: String) -> String? { self[key] as? String }
    func int(_ key: String) -> Int? {
        guard let n = self[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return self[key] as? Int
    }
    func dbl(_ key: String) -> Double? {
        guard let n = self[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }
    func bool(_ key: String) -> Bool? { self[key] as? Bool }
    func dict(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    func dicts(_ key: String) -> [[String: Any]]? { self[key] as? [[String: Any]] }
}

func parseJSONDict(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
func encodeJSON(_ value: Any) -> Data? { try? JSONSerialization.data(withJSONObject: value) }

/// A JavaScript string literal for `text`.
public func jsString(_ text: String) -> String { String(String(decoding: encodeJSON([text])!, as: UTF8.self).dropFirst().dropLast()) }

/// The tool's text for a JavaScript value: strings as they are, everything else as pretty JSON.
public func json(_ value: Any?) -> String {
    guard let value, !(value is NSNull) else { return "null" }
    if let text = value as? String { return text }
    guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .prettyPrinted, .withoutEscapingSlashes]) else { return "\(value)" }
    return String(decoding: data, as: UTF8.self)
}

func listing(_ header: String, _ lines: [String]) -> String { header + "\n" + (lines.isEmpty ? "none" : lines.joined(separator: "\n")) }

/// Runs a system tool with a deadline. Returns its exit status (-1 on timeout or launch failure) and standard output.
func runTool(_ path: String, _ args: [String], timeout: Double) -> (status: Int32, output: String) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    process.standardInput = FileHandle.nullDevice; process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    guard (try? process.run()) != nil else { return (-1, "") }
    var output = Data()
    let reader = Thread { output = pipe.fileHandleForReading.readDataToEndOfFile(); done.signal() }
    reader.start()
    let end = DispatchTime.now() + timeout
    guard done.wait(timeout: end) == .success, done.wait(timeout: end) == .success else {
        process.terminate(); return (-1, "")
    }
    return (process.terminationStatus, String(decoding: output, as: UTF8.self))
}
