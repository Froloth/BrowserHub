public import ABCore
internal import AppKit
internal import CryptoKit
public import Foundation
internal import WebKit

/// One WebKit browser session: a window, its tabs (one WKWebView each, sharing one website data store), and who
/// controls it. Only the selected tab is in the window, so other tabs report `visibilityState` "hidden".
@MainActor
final class WebKitSession: NSObject {
    struct Tab {
        let id: String
        let view: WKWebView
        let opener: String?
        let navigation: TabNavigation

        @MainActor func close() {
            navigation.close()
            view.uiDelegate = nil
            view.stopLoading()
        }
    }

    let name: String
    let presentation: Presentation
    let profile: ProfileChoice
    let configuration: WKWebViewConfiguration
    let window: NSWindow
    var tabs: [Tab] = []
    var selected: String?
    private weak var dialogSheet: NSWindow?
    private(set) var lastDialogMessage: String?
    var control = BackendControl()
    /// Isolated worlds made in this session by execution context id, with the generation each was made in. Held
    /// strongly: WebKit drops a content world, and its globals, once nothing references it.
    var worlds: [Int: (generation: Int, world: WKContentWorld)] = [:]
    var nextWorld = 1
    var nextTab = 1
    /// A key-up that belongs to a key whose editing command already ran.
    var skipKeyUp = false

    init(name: String, presentation: Presentation, profile: ProfileChoice, store: WKWebsiteDataStore) {
        (self.name, self.presentation, self.profile) = (name, presentation, profile)
        configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        window = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 1280, height: 800),
            styleMask: [.titled, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.title = "BrowserHub WebKit — \(name)"
        // The selected tab's view sits in a container that fills the window and follows its size.
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
        container.autoresizesSubviews = true
        window.contentView = container
    }

    var selectedTab: Tab? { tabs.first { $0.id == selected } }
    var selectedView: WKWebView? { selectedTab?.view }

    func view() throws(ABError) -> WKWebView { try tab().view }

    func tab() throws(ABError) -> Tab {
        guard let tab = selectedTab else {
            throw ABError(.targetNotFound, "session \(name) has no tab", hint: "open a tab with the open action")
        }
        return tab
    }

    /// The tab for an `open`: the first tab while it has never loaded a page, else a new one.
    func tabForOpen() -> Tab {
        if tabs.count == 1, let first = tabs.first, first.view.url == nil, !first.view.isLoading {
            select(first.id)
            return first
        }
        return addTab()
    }

    @discardableResult
    func addTab(configuration supplied: WKWebViewConfiguration? = nil, opener: String? = nil) -> Tab {
        let view = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: supplied ?? configuration)
        let tab = Tab(id: "w\(nextTab)", view: view, opener: opener, navigation: TabNavigation())
        nextTab += 1
        view.navigationDelegate = tab.navigation
        view.uiDelegate = self
        tabs.append(tab)
        if opener == nil || control.isHuman { select(tab.id) }
        return tab
    }

    func closeTab(at index: Int) {
        let tab = tabs[index]
        if selected == tab.id { detachSelected() }
        tabs.remove(at: index).close()
        if selected == nil, let next = tabs.first(where: { $0.id == tab.opener }) ?? tabs.last {
            select(next.id)
        }
    }

    func select(_ id: String) {
        guard let tab = tabs.first(where: { $0.id == id }), let container = window.contentView else { return }
        if selected != id { dismissDialog() }
        selected = id
        for other in container.subviews where other !== tab.view { other.removeFromSuperview() }
        if tab.view.superview !== container {
            tab.view.frame = container.bounds
            tab.view.autoresizingMask = [.width, .height]
            container.addSubview(tab.view)
        }
        window.makeFirstResponder(tab.view)
    }

    /// Takes the selected tab's view out of the window, as when its tab closes.
    func detachSelected() {
        dismissDialog()
        selectedView?.removeFromSuperview()
        selected = nil
    }
}

extension WebKitSession: WKUIDelegate {
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for _: WKNavigationAction, windowFeatures _: WKWindowFeatures
    ) -> WKWebView? {
        guard let opener = tabs.first(where: { $0.view === webView }) else { return nil }
        // WebKit supplies the related view configuration and performs the load, including any POST body.
        return addTab(configuration: configuration, opener: opener.id).view
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let index = tabs.firstIndex(where: { $0.view === webView }) { closeTab(at: index) }
    }

    func dismissDialog() {
        if let dialogSheet, dialogSheet.sheetParent === window { window.endSheet(dialogSheet, returnCode: .cancel) }
    }

    private func dialog(_ view: WKWebView, _ frame: WKFrameInfo, _ message: String) -> NSAlert? {
        guard control.isHuman, window.isVisible, selectedView === view, window.attachedSheet == nil else {
            lastDialogMessage = message
            return nil
        }
        let alert = NSAlert()
        dialogSheet = alert.window
        alert.messageText = frame.securityOrigin.host
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        return alert
    }

    func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) {
        guard let alert = dialog(webView, frame, message) else {
            completionHandler()
            return
        }
        alert.beginSheetModal(for: window) { _ in completionHandler() }
    }

    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
        guard let alert = dialog(webView, frame, message) else {
            completionHandler(false)
            return
        }
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { completionHandler($0 == .alertFirstButtonReturn) }
    }

    func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void
    ) {
        guard let alert = dialog(webView, frame, prompt) else {
            completionHandler(nil)
            return
        }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            completionHandler(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
    }
}

/// The WebKit sessions of the daemon, on the main actor.
@MainActor
public final class WebKitHost {
    public static let shared = WebKitHost()

    private var sessions: [String: WebKitSession] = [:]
    /// The canonical BrowserHub home. Named profiles are keyed by it, so a test home never opens the user's data.
    private var home = ""
    private var applicationStarted = false

    private init() {}

    /// Sets the home that keys named profiles. Called once when the daemon starts.
    public func configure(home: String) {
        self.home = Self.canonical(home)
    }

    /// The real path of an existing folder (so `/tmp/x` and `/private/tmp/x` are one), else the path as given.
    /// `standardizedFileURL` would drop `/private` again, so it is not used.
    nonisolated public static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The identifier of the WebKit data store of a named profile: derived from the backend, the canonical home and
    /// the name, so two homes never share a store.
    nonisolated public static func storeIdentifier(home: String, profile: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("BrowserHub\u{0}webkit\u{0}\(home)\u{0}\(profile)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let tuple = (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        )
        return UUID(uuid: tuple)
    }

    /// AppKit runs on the main thread of the menu app already. `browserctl daemon` parks its main thread in a
    /// dispatch loop; the first WebKit session starts AppKit there, without a Dock icon and without taking focus.
    private func startApplication(visible: Bool) {
        let application = NSApplication.shared
        if visible, application.activationPolicy() == .prohibited { application.setActivationPolicy(.accessory) }
        guard !applicationStarted else { return }
        applicationStarted = true
        if application.isRunning { return }
        if !visible { application.setActivationPolicy(.prohibited) }
        application.finishLaunching()
        // Not from the main queue: a block that never returns would hold every later main-queue block back.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated { NSApplication.shared.run() }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    func session(_ name: String) throws(ABError) -> WebKitSession {
        guard let session = sessions[name] else {
            throw ABError(.sessionNotFound, "no webkit session \(name)", hint: "open a page in it first")
        }
        return session
    }

    func existing(_ name: String) -> WebKitSession? { sessions[name] }

    /// The session `name`, opened with `presentation` and `profile` when it is not open. An open session keeps its
    /// choices; asking for different ones is refused, never switched.
    func open(_ name: String, presentation: Presentation?, profile: ProfileChoice?) throws(ABError) -> WebKitSession {
        if let session = sessions[name] {
            if let presentation, presentation != session.presentation {
                throw ABError(
                    .invalidArguments, "webkit session \(name) is \(session.presentation.rawValue)",
                    hint: "quit it first or use another session name")
            }
            if let profile, profile != session.profile {
                throw ABError(
                    .invalidArguments, "webkit session \(name) uses profile \(session.profile.name)",
                    hint: "quit it first or use another session name")
            }
            return session
        }
        let chosenProfile = profile ?? .sessionDefault(name)
        let chosenPresentation = presentation ?? .offscreen
        guard Thread.isMainThread else { throw ABError(.internalError, "WebKit sessions open on the main thread") }
        // AppKit first: WebKit initializes against the running application.
        startApplication(visible: chosenPresentation == .visible)
        if case .named(let profileName) = chosenProfile,
            let holder = sessions.values.first(where: { $0.profile == chosenProfile }) {
            throw ABError(
                .profileInUse, "webkit profile \(profileName) is open in session \(holder.name)",
                hint: "one session writes a profile at a time")
        }
        let store: WKWebsiteDataStore
        switch chosenProfile {
        case .privateContext: store = .nonPersistent()
        case .named(let profileName):
            guard !home.isEmpty else { throw ABError(.internalError, "the WebKit host has no home") }
            store = WKWebsiteDataStore(forIdentifier: Self.storeIdentifier(home: home, profile: profileName))
        }
        let session = WebKitSession(name: name, presentation: chosenPresentation, profile: chosenProfile, store: store)
        session.addTab()
        if chosenPresentation == .visible {
            // The app is never active here, so a plain orderFront may leave the window off screen and the page hidden.
            session.window.center()
            session.window.orderFrontRegardless()
        }
        sessions[name] = session
        return session
    }

    func close(_ name: String) throws(ABError) {
        let session = try session(name)
        for tab in session.tabs { tab.close() }
        session.window.orderOut(nil)
        session.detachSelected()
        session.tabs.removeAll()
        sessions[name] = nil
    }

    /// The control generation of an open session, or nil.
    public func generation(of name: String) -> Int? { sessions[name]?.control.generation }

    /// The presentation of an open session, or nil.
    public func presentation(of name: String) -> Presentation? { sessions[name]?.presentation }

    /// Admits one call: opens the session unless the action only reads tabs or quits, refuses the action while a
    /// person controls the session, and refuses a write whose caller arrived under an earlier generation. Returns
    /// the generation the call runs under.
    public func admit(
        _ name: String, action: String, presentation: Presentation?, profile: ProfileChoice?, arrival: Int?
    ) throws(ABError) -> Int {
        let session =
            if action == "quit" || action == "tabs" { try self.session(name) } else {
                try open(name, presentation: presentation, profile: profile)
            }
        if let refusal = session.control.admission(of: action, session: name) { throw refusal }
        if BackendActions.writes.contains(action), let arrival,
            let refusal = session.control.intentionCheck(arrival: arrival, action: action, session: name) {
            throw refusal
        }
        return session.control.generation
    }

    /// A person takes control: the window comes to the front, also for an offscreen session.
    public func take(_ name: String, owner: String) throws(ABError) -> Bool {
        let session = try session(name)
        let changed = try session.control.take(owner: owner)
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.activate()
        session.window.makeKeyAndOrderFront(nil)
        session.window.orderFrontRegardless()
        return changed
    }

    public func release(_ name: String, owner: String, force: Bool) throws(ABError) {
        let session = try session(name)
        try session.control.release(owner: owner, force: force)
        session.dismissDialog()
        if session.presentation == .offscreen { session.window.orderOut(nil) }
    }

    /// The open sessions, for the menu and `control status`.
    public func summaries() -> [WebKitSessionSummary] {
        sessions.values.sorted { $0.name < $1.name }.map { session in
            let owner: String? =
                if case .human(let owner) = session.control.state { owner } else { nil }
            return WebKitSessionSummary(
                name: session.name, presentation: session.presentation, profile: session.profile.name,
                tabs: session.tabs.count, humanOwner: owner, generation: session.control.generation,
                url: session.selectedView?.url?.absoluteString, window: windowState(session))
        }
    }
}

extension WebKitHost {
    /// Facts about the session's window that decide whether WebKit reports the page visible.
    private func windowState(_ session: WebKitSession) -> String {
        let application = NSApplication.shared
        let policy =
            switch application.activationPolicy() {
            case .regular: "regular"
            case .accessory: "accessory"
            case .prohibited: "prohibited"
            @unknown default: "unknown"
            }
        let window = session.window
        return "window visible=\(window.isVisible) occlusionVisible=\(window.occlusionState.contains(.visible)) "
            + "onScreen=\(window.screen != nil) key=\(window.isKeyWindow) "
            + "viewInWindow=\(session.selectedView?.window === window) "
            + "appRunning=\(application.isRunning) appActive=\(application.isActive) policy=\(policy)"
    }
}

/// What the menu and `control status` show of a WebKit session. It holds no page content.
public struct WebKitSessionSummary: Sendable, Equatable {
    public let name: String
    public let presentation: Presentation
    public let profile: String
    public let tabs: Int
    public let humanOwner: String?
    public let generation: Int
    public let url: String?
    /// Window and application state, for diagnosing a page that reports itself hidden.
    public let window: String
}
