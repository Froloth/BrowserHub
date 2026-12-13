internal import ABChromium
internal import ABCore
internal import ABDaemon
internal import ABProtocol
internal import ABWebKit
internal import BrowserKit
internal import Darwin
internal import Foundation
internal import Synchronization

/// What both backend routes share: argument parsing, the ref check, the capability report and control arguments.
enum BackendArguments {
    static func session(_ args: [String: Any]) throws -> SessionID {
        let raw = args["session"] ?? SessionID.default.rawValue
        guard let name = raw as? String else {
            throw BrowserError(.invalidRequest, "session must be a string.", code: "invalid_arguments")
        }
        do throws(ABError) {
            return try SessionID(name)
        } catch {
            throw BrowserError(
                .invalidRequest, "session \"\(name)\" is not a session name: \(error.message)",
                code: "invalid_arguments")
        }
    }

    static func profile(_ args: [String: Any]) throws -> ProfileChoice? {
        guard let raw = args["profile"] else { return nil }
        guard let name = raw as? String else {
            throw BrowserError(.invalidRequest, "profile must be a string.", code: "invalid_arguments")
        }
        return try value { () throws(ABError) in try ProfileChoice(parsing: name) }
    }

    static func presentation(_ args: [String: Any]) throws -> Presentation? {
        guard let raw = args["presentation"] else { return nil }
        guard let name = raw as? String else {
            throw BrowserError(.invalidRequest, "presentation must be a string.", code: "invalid_arguments")
        }
        return try value { () throws(ABError) in try Presentation(parsing: name) }
    }

    /// A `control` call: the operation, the person's name, whether to recover another owner's lease, and whether
    /// `take` also asks for a window.
    struct ControlRequest {
        let op: String
        let owner: String
        let force: Bool
        /// True only when `take` was given `headed`. Nothing relaunches a session unless a person asks for it.
        let headed: Bool
    }

    /// The control request of `args`. Only a terminal takes or releases.
    static func control(_ args: [String: Any], defaultOwner: String = "terminal") throws -> ControlRequest {
        let op = args["op"] as? String ?? "status"
        guard ["status", "take", "release"].contains(op) else {
            throw BrowserError(.invalidRequest, "control op is take, release or status.", code: "invalid_arguments")
        }
        let owner = args["owner"] as? String ?? defaultOwner
        let valid = (1...64).contains(owner.utf8.count) && owner.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "."):
                true
            default: false
            }
        }
        guard valid else {
            throw BrowserError(
                .invalidRequest, "owner is 1-64 letters, digits, '.', '-' or '_'.", code: "invalid_arguments")
        }
        let force = args["force"] as? Bool == true || args["force"] as? String == "true"
        let headed = args["headed"] as? Bool == true || args["headed"] as? String == "true"
        if headed, op != "take" {
            throw BrowserError(.invalidRequest, "headed goes with control take only.", code: "invalid_arguments")
        }
        if op != "status", args["_interface"] as? String != "terminal" {
            throw BrowserError(
                .refused,
                "Only a person in the terminal takes or releases control: "
                    + "browserctl browser --backend B --session S control take|release.",
                code: "policy_blocked")
        }
        return ControlRequest(op: op, owner: owner, force: force, headed: headed)
    }

    static func capabilities(_ backend: BackendKind, presentation: Presentation) -> String {
        let rows = BackendCapabilities.report(backend: backend, presentation: presentation)
            .map { "\($0.0): \($0.1.label)" }
        return "Capabilities of the \(backend.rawValue) backend (\(presentation.rawValue); what this build implements, "
            + "not proof; see docs/CAPABILITY_LEDGER.md):\n" + rows.joined(separator: "\n")
    }

    static func checkRef(
        _ ref: String, backend: BackendKind, generation: String?, document: String?, args: [String: Any]
    ) throws {
        let session = try session(args).rawValue
        try value { () throws(ABError) in
            let parsed = try BackendRef(parsing: ref)
            // Before any browser starts (no document yet): only the backend and session are checked.
            let error =
                document == nil
                ? parsed.scopeMismatch(backend: backend, session: session)
                : parsed.mismatch(backend: backend, session: session, generation: generation, currentDocument: document)
            if let error { throw error }
        }
    }

    /// Runs `body` and gives its engine error as the `browser` tool's.
    static func value<T>(_ body: () throws(ABError) -> T) throws -> T {
        do throws(ABError) {
            return try body()
        } catch {
            throw browserError(error)
        }
    }
}
