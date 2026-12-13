internal import ABCore
internal import AppKit
public import BrowserKit
public import Foundation
internal import Synchronization
internal import WebKit

/// The WebKit backend under BrowserKit's `CDPEngine`: the few CDP commands that engine sends, answered by a WKWebView.
/// Scripts run only in a `WKContentWorld` of BrowserHub, so the page's own scripts see nothing. Input goes to the view
/// as macOS mouse and key events and as text insertion, which the page receives as trusted events. Nothing is clicked
/// or dispatched by script. Each input command checks the control lease and the caller's generation first.
public final class WebKitTransport: CDPTransport {
    public let session: String
    /// The generation the caller saw when it arrived, for writes; nil for reads.
    public let expectedGeneration: Int?
    private let worlds: WorldStore

    public init(session: String, expectedGeneration: Int?, worlds: WorldStore) {
        (self.session, self.expectedGeneration, self.worlds) = (session, expectedGeneration, worlds)
    }

    public var world: IsolatedWorld? {
        get { worlds.get(session) }
        set { worlds.set(newValue, for: session) }
    }
    public var appName: String { "WebKit" }
    public var pid: pid_t? { nil }

    public func cdp(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        let encoded = try Self.encode(params)
        let name = session, expected = expectedGeneration
        let reply: Data
        do {
            reply = try MainHop.run(seconds: method.hasPrefix("Input.") ? 10 : 25) { finish in
                WebKitCommands.run(method, encoded, session: name, expectedGeneration: expected, finish)
            }
        } catch {
            throw Self.browserError(error, sent: method.hasPrefix("Input.") ? [method] : [])
        }
        return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
    }

    public func requests() throws -> [[String: Any]] {
        throw BrowserError(
            .unsupported, "The WebKit backend has no network inspection: WKWebView does not report requests.",
            code: "unsupported")
    }

    public func tabs() throws -> String {
        let name = session
        let rows = try bridge { () throws(ABError) in
            let current = try WebKitHost.shared.session(name)
            return current.tabs.map { tab in
                let mark = tab.id == current.selected ? " *" : ""
                return "\(tab.id)\(mark) \(tab.view.title ?? "") — \(tab.view.url?.absoluteString ?? "about:blank")"
            }
        }
        return "Tabs (id, * = the tab BrowserHub works on):\n" + rows.joined(separator: "\n")
    }

    public func nav(_ action: String, _ argument: String) throws {
        let name = session, expected = expectedGeneration
        let url: URL?
        if action == "open" || action == "navigate" {
            do {
                url = URL(string: try PageURL(parsing: argument).rawValue)
            } catch {
                throw Self.browserError(error, sent: [])
            }
        } else {
            url = nil
        }
        defer { world = nil }
        do {
            try MainHop.run(seconds: 15) { finish in
                do throws(ABError) {
                    let current = try WebKitHost.shared.session(name)
                    try WebKitCommands.admitInput(current, expectedGeneration: expected)
                    try WebKitCommands.navigate(current, action, argument, url: url, finish: finish)
                } catch {
                    finish(.failure(error))
                }
            }
        } catch {
            throw Self.browserError(error, sent: [])
        }
    }

    public func quit() throws {
        let name = session
        try bridge { () throws(ABError) in try WebKitHost.shared.close(name) }
        world = nil
    }

    private func bridge<T: Sendable>(_ body: @escaping @MainActor @Sendable () throws(ABError) -> T) throws -> T {
        do {
            return try MainHop.sync(body)
        } catch {
            throw Self.browserError(error, sent: [])
        }
    }

    private static func encode(_ params: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(params),
            let data = try? JSONSerialization.data(withJSONObject: params)
        else { throw BrowserError(.invalidRequest, "The command parameters are not JSON.") }
        return data
    }

    /// The `browser` tool's error for a WebKit host error. A timeout after input went out has an unknown effect.
    static func browserError(_ error: ABError, sent: [String]) -> BrowserError {
        let kind: BrowserError.Kind =
            switch error.code {
            case .invalidArguments: .invalidRequest
            case .timeout: .timeout
            case .sessionNotFound, .targetNotFound: .missingTab
            case .policyBlocked, .humanRequired, .profileInUse, .staleRef: .refused
            case .engineError where error.message.contains("unsupported"): .unsupported
            default: .browser
            }
        var message = error.message + " [\(error.code.rawValue)]"
        if let hint = error.hint { message += "\nhint: " + hint }
        let unknown = error.code == .timeout && !sent.isEmpty
        return BrowserError(kind, message, sent: sent, code: unknown ? "effect_unknown" : error.code.rawValue)
    }
}

/// BrowserHub's isolated world per WebKit session, kept between calls.
public final class WorldStore: Sendable {
    private let worlds = Mutex<[String: IsolatedWorld]>([:])
    public init() {}
    func get(_ session: String) -> IsolatedWorld? { worlds.withLock { $0[session] } }
    func set(_ world: IsolatedWorld?, for session: String) { worlds.withLock { $0[session] = world } }
}
