// The `browser` tool of mac-cu 2.3.0: arguments, actions and result text.
// Moved from mac-pilot 6965390 mac-cu-src/Browser.swift (see THIRD_PARTY_NOTICES.md).
import Foundation

/// What a host such as the MCP server (BH-2) or the menu bar app (BH-5) adds around the tool.
/// BrowserKit itself asks for no permission and reads no window.
public protocol BrowserHost: AnyObject {
    /// Called before an engine is used. Throw to refuse.
    func approve(engine: String) throws
    /// A line put before the result, such as the browser window's title, or nil.
    func windowLabel(pid: pid_t) -> String?
}
public extension BrowserHost {
    func approve(engine: String) throws {}
    func windowLabel(pid: pid_t) -> String? { nil }
}

/// A tool result: text, and a base64 JPEG for `screenshot`.
public struct BrowserResult: Equatable {
    public var text: String
    public var jpeg: String?
}

/// One owner's `browser` tool. It keeps the last page read per tab, so a repeated `page` returns only the changes.
public final class BrowserTool {
    private let devTools: DevToolsEngines
    private let extensions: ExtensionEngines
    private let appleEvents: AppleEventsEngines
    private let hosted: [String: HostedEngine]
    private weak var host: BrowserHost?
    private var pages: [String: BrowserPage] = [:]
    private var pageOrder: [String] = []
    private var lastPage: [String: String] = [:]

    public init(devTools: DevToolsEngines = DevToolsEngines(), extensions: ExtensionEngines = ExtensionEngines(),
                appleEvents: AppleEventsEngines = AppleEventsEngines(), hosted: [String: HostedEngine] = [:],
                host: BrowserHost? = nil) {
        self.devTools = devTools
        self.extensions = extensions
        self.appleEvents = appleEvents
        self.hosted = hosted
        self.host = host
    }

    /// The engine a daemon extension added under `name`, if any.
    public func hostedEngine(_ name: String) -> HostedEngine? { hosted[name] }

    func engine(_ name: String, action: String, browser: String? = nil, profile: String? = nil,
                args: [String: Any] = [:]) throws -> BrowserEngine {
        if let hostedEngine = hosted[name] {
            try host?.approve(engine: name)
            return try hostedEngine.engine(action: action, args: args)
        }
        switch name {
        case "devtools":
            try host?.approve(engine: name)
            return try devTools.engine(action: action)
        case "apple_events":
            try host?.approve(engine: name)
            return try appleEvents.engine(browser: browser)
        case "extension":
            try host?.approve(engine: name)
            return try extensions.engine(action: action, profile: profile)
        case "automated_chrome":
            throw BrowserError(.unsupported, "The automated_chrome engine runs in the BrowserHub daemon; call it through the daemon.")
        default: throw BrowserError(.invalidRequest, "engine is \"apple_events\", \"extension\", \"devtools\" or \"automated_chrome\".")
        }
    }

    private func pageResponse(_ engine: BrowserEngine, engineName: String, args: [String: Any]) throws -> String {
        let page = BrowserPage(try engine.pageData(textLimit: args.int("text_limit") ?? 4000))
        guard let documentID = page.documentID else { return page.fullPage }
        let key = engineName + "\n" + (args.str("browser") ?? "") + "\n" + documentID
        let lastKey = engineName + "\n" + (args.str("browser") ?? "")
        let priorTab = lastPage[lastKey]
        let previous = pages.updateValue(page, forKey: key)
        lastPage[lastKey] = key
        pageOrder.removeAll { $0 == key }
        pageOrder.append(key)
        if pageOrder.count > 32 { pages.removeValue(forKey: pageOrder.removeFirst()) }
        guard args.str("tree") != "full", priorTab == key, let previous else { return page.fullPage }
        return page.compact(since: previous)
    }

    /// Runs one `browser` call with the mac-cu 2.3.0 arguments.
    public func call(_ args: [String: Any]) throws -> BrowserResult {
        guard let requestedAction = args.str("action") else { throw BrowserError(.invalidRequest, "browser needs \"action\".") }
        let action = requestedAction == "select" ? "select_tab" : requestedAction
        let engineName = args.str("engine") ?? "apple_events"
        // Migration plan Q1: BrowserHub sends no page to a decision service, so verify is refused before anything runs.
        if args["verify"] != nil {
            throw BrowserError(.unsupported, "BrowserHub has no verify: it does not send pages to a decision service. Read the page with the page action instead.")
        }
        let engine = try self.engine(engineName, action: action, browser: args.str("browser"), profile: args.str("profile"), args: args)
        let appleEngine = engine as? AppleEventsEngine
        _ = appleEngine?.takeRetryNote()
        do { return try run(action, args, engine, engineName, appleEngine) }
        catch let error as BrowserError {
            // A read sent again is told, also when the action failed later.
            guard let note = appleEngine?.takeRetryNote() else { throw error }
            throw BrowserError(error.kind, error.message + "\n" + note, sent: error.sent)
        }
    }

    private func run(_ action: String, _ args: [String: Any], _ engine: BrowserEngine, _ engineName: String, _ appleEngine: AppleEventsEngine?) throws -> BrowserResult {
        func req(_ k: String) throws -> String {
            if let v = args.str(k), !v.isEmpty { return v }
            if let v = args[k] as? NSNumber { return v.stringValue }
            throw BrowserError(.invalidRequest, "\(action) needs \"\(k)\".")
        }
        func idx() throws -> Int { guard let v = args.int("element") else { throw BrowserError(.invalidRequest, "\(action) needs \"element\" from the page action.") }; return v }
        let limit = args.int("limit") ?? 50, wait15 = { try waitForPage(engine, selector: nil, seconds: 15) }
        var text: String, image: String?
        switch action {
        case "tabs": text = try engine.tabs()
        case "open": try engine.nav(action, try req("url")); text = "Opened a new tab: " + (try wait15())
        case "navigate": try engine.nav(action, try req("url")); text = "Navigated: " + (try wait15())
        case "select_tab": let t = try req("tab"); try engine.nav(action, t); text = "Selected tab \(t)."
        case "close_tab": let t = try req("tab"); try engine.nav(action, t); text = "Closed tab \(t)."
        case "back", "forward", "reload": try engine.nav(action, ""); text = "\(action): " + (try wait15())
        case "js": text = json(try engine.runJS(try req("code")))
        case "page": text = try pageResponse(engine, engineName: engineName, args: args)
        case "click": text = try engine.click(try idx())
        case "fill": text = try engine.fill(try idx(), args.str("text") ?? "")
        case "key": text = try engine.press(try req("key"))
        case "wait": text = try waitForPage(engine, selector: args.str("selector"), seconds: args.dbl("seconds") ?? 10)
        case "screenshot":
            guard let jpeg = try engine.screenshot() else { throw BrowserError(.browser, "No screenshot of the browser window.") }
            (image, text) = (jpeg, engine is AppleEventsEngine ? "Screenshot of the browser window." : "Screenshot of the page.")
        case "network": text = try engine.network(filter: args.str("filter"), limit: limit)
        case "response_body": text = try engine.responseBody(try req("request_id"))
        case "console": text = try engine.console(limit: limit)
        case "cookies": text = try engine.cookies()
        case "quit": try engine.quit(); text = hosted[engineName]?.quitText(args) ?? "Closed the devtools Chrome."
        default: throw BrowserError(.invalidRequest, "Unknown browser action \"\(action)\".")
        }
        if args.bool("read") == true, ["click", "fill", "key", "navigate", "select_tab"].contains(action) {
            do { text += "\n\n" + (try pageResponse(engine, engineName: engineName, args: args)) }
            catch { text += "\n\nPage read failed: " + ((error as? BrowserError)?.message ?? error.localizedDescription) }
        }
        if let note = appleEngine?.takeRetryNote() { text += "\n\n" + note }
        if let hostedEngine = hosted[engineName] {
            do { try hostedEngine.finished(action: action, args: args) }
            catch let error as BrowserError { throw BrowserError(error.kind, text + "\n\n" + error.message, sent: error.sent.isEmpty ? [action] : error.sent) }
            if let label = hostedEngine.label(args) { text = label + "\n" + text }
        }
        if action != "quit", let pid = engine.pid, let label = host?.windowLabel(pid: pid) { text = label + "\n" + text }
        return BrowserResult(text: text, jpeg: image)
    }
}
