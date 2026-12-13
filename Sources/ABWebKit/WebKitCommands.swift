internal import ABCore
internal import AppKit
internal import Foundation
internal import WebKit

/// The CDP commands of `CDPEngine`, carried out on a WKWebView on the main actor. Every answer is JSON data.
@MainActor
enum WebKitCommands {
    typealias Finish = @Sendable (Result<Data, ABError>) -> Void

    static func run(
        _ method: String, _ encoded: Data, session name: String, expectedGeneration: Int?, _ finish: @escaping Finish
    ) {
        do throws(ABError) {
            let params = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any] ?? [:]
            let session = try WebKitHost.shared.session(name)
            switch method {
            case "Page.getFrameTree":
                _ = try session.view()
                finish(.success(json(["frameTree": ["frame": ["id": "main"]]])))
            case "Page.createIsolatedWorld":
                _ = try session.view()
                let context = session.nextWorld
                session.nextWorld += 1
                // Worlds of earlier generations are never used again; drop them.
                session.worlds = session.worlds.filter { $0.value.generation == session.control.generation }
                let world = WKContentWorld.world(name: "BrowserHub-\(context)")
                session.worlds[context] = (session.control.generation, world)
                finish(.success(json(["executionContextId": context])))
            case "Runtime.evaluate":
                try evaluate(session, params, finish)
            case "Input.dispatchMouseEvent":
                try admitInput(session, expectedGeneration: expectedGeneration)
                try mouse(session.view(), session.window, params)
                finish(.success(json([:])))
            case "Input.dispatchKeyEvent":
                try admitInput(session, expectedGeneration: expectedGeneration)
                try key(session, params)
                finish(.success(json([:])))
            case "Input.insertText":
                try admitInput(session, expectedGeneration: expectedGeneration)
                try session.view().insertText(params["text"] as? String ?? "")
                finish(.success(json([:])))
            case "Page.captureScreenshot":
                try screenshot(session, finish)
            case "Network.getCookies":
                try cookies(session, finish)
            default:
                throw ABError(.engineError, "\(method) is unsupported on the WebKit backend")
            }
        } catch {
            finish(.failure(error))
        }
    }

    /// `open`, `navigate`, `select_tab`, `close_tab`, `back`, `forward` or `reload` in `session`.
    static func navigate(_ session: WebKitSession, _ action: String, _ argument: String, url: URL?) throws(ABError) {
        switch action {
        case "open":
            if let url { session.tabForOpen().load(URLRequest(url: url)) }
        case "navigate":
            if let url { try session.view().load(URLRequest(url: url)) }
        case "select_tab", "close_tab":
            try tab(session, action, argument)
        case "back": try session.view().goBack()
        case "forward": try session.view().goForward()
        case "reload": try session.view().reload()
        default: throw ABError(.invalidArguments, "unknown navigation \(action)")
        }
    }

    private static func tab(_ session: WebKitSession, _ action: String, _ id: String) throws(ABError) {
        guard let index = session.tabs.firstIndex(where: { $0.id == id }) else {
            throw ABError(.targetNotFound, "no tab \(id) in webkit session \(session.name)")
        }
        guard action == "close_tab" else {
            session.select(id)
            return
        }
        if session.selected == id { session.detachSelected() }
        session.tabs.remove(at: index).view.stopLoading()
        if session.selected == nil, let last = session.tabs.last { session.select(last.id) }
    }

    /// Refuses input while a person controls the session, or when control changed hands after the caller arrived.
    static func admitInput(_ session: WebKitSession, expectedGeneration: Int?) throws(ABError) {
        if let refusal = session.control.admission(of: "click", session: session.name) { throw refusal }
        if let expectedGeneration,
            let refusal = session.control.intentionCheck(
                arrival: expectedGeneration, action: "click", session: session.name) {
            throw refusal
        }
    }

    private static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }

    private static func evaluate(_ session: WebKitSession, _ params: [String: Any], _ finish: @escaping Finish)
        throws(ABError) {
        let view = try session.view()
        let context = params["contextId"] as? Int ?? 0
        // A world made before a takeover or handback is gone: CDPEngine makes a new one and reads the page again.
        guard let entry = session.worlds[context], entry.generation == session.control.generation else {
            throw ABError(.engineError, "stale execution context \(context)")
        }
        let expression = params["expression"] as? String ?? ""
        view.evaluateJavaScript(expression, in: nil, in: entry.world) { result in
            switch result {
            case .success(let value):
                finish(.success(json(["result": ["value": jsonSafe(value)]])))
            case .failure(let error as NSError) where error.domain == WKError.errorDomain:
                if error.code == WKError.Code.javaScriptResultTypeIsUnsupported.rawValue {
                    finish(.success(json(["result": [String: Any]()])))
                    return
                }
                let message =
                    error.userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                let value = message.contains("BrowserHub: not its world") ? "BrowserHub: not its world" : message
                finish(.success(json(["exceptionDetails": ["exception": ["value": value, "description": message]]])))
            case .failure(let error):
                let reason = error.localizedDescription
                finish(.failure(ABError(.engineError, "WebKit could not run the script: \(reason)")))
            }
        }
    }

    /// A JSON value for a script result. Dates and other objects become their description.
    private static func jsonSafe(_ value: Any) -> Any {
        if JSONSerialization.isValidJSONObject([value]) { return value }
        return String(describing: value)
    }

    private static func mouse(_ view: WKWebView, _ window: NSWindow, _ params: [String: Any]) throws(ABError) {
        guard let x = params["x"] as? Double, let y = params["y"] as? Double, x.isFinite, y.isFinite else {
            throw ABError(.invalidArguments, "a mouse event needs x and y")
        }
        let point = view.convert(NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
        let type: NSEvent.EventType
        switch params["type"] as? String {
        case "mouseMoved": type = .mouseMoved
        case "mousePressed": type = .leftMouseDown
        case "mouseReleased": type = .leftMouseUp
        default: throw ABError(.invalidArguments, "unknown mouse event \(params["type"] ?? "")")
        }
        guard
            let event = NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: params["clickCount"] as? Int ?? 1, pressure: type == .leftMouseDown ? 1 : 0)
        else { throw ABError(.engineError, "could not make a mouse event") }
        switch type {
        case .leftMouseDown:
            window.makeFirstResponder(view)
            view.mouseDown(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        default: view.mouseMoved(with: event)
        }
    }

    private static func key(_ session: WebKitSession, _ params: [String: Any]) throws(ABError) {
        let view = try session.view()
        let type = params["type"] as? String ?? "keyDown"
        if type == "keyUp", session.skipKeyUp {
            session.skipKeyUp = false
            return
        }
        // An editing command such as cmd+a runs as the menu command does.
        if let command = (params["commands"] as? [String])?.first {
            session.window.makeFirstResponder(view)
            NSApplication.shared.sendAction(Selector(command + ":"), to: view, from: nil)
            session.skipKeyUp = true
            return
        }
        let modifiers = params["modifiers"] as? Int ?? 0
        let key = try MacKey(
            code: params["code"] as? String, key: params["key"] as? String ?? "", text: params["text"] as? String,
            modifiers: modifiers)
        var flags: NSEvent.ModifierFlags = []
        if modifiers & 1 != 0 { flags.insert(.option) }
        if modifiers & 2 != 0 { flags.insert(.control) }
        if modifiers & 4 != 0 { flags.insert(.command) }
        if modifiers & 8 != 0 { flags.insert(.shift) }
        guard
            let event = NSEvent.keyEvent(
                with: type == "keyUp" ? .keyUp : .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: session.window.windowNumber,
                context: nil, characters: key.characters, charactersIgnoringModifiers: key.charactersIgnoringModifiers,
                isARepeat: false, keyCode: key.keyCode)
        else { throw ABError(.engineError, "could not make a key event") }
        session.window.makeFirstResponder(view)
        if type == "keyUp" { view.keyUp(with: event) } else { view.keyDown(with: event) }
    }

    /// A JPEG of the selected tab in device pixels, as Chrome's `Page.captureScreenshot` gives it.
    private static func screenshot(_ session: WebKitSession, _ finish: @escaping Finish) throws(ABError) {
        let view = try session.view()
        let scale = session.window.backingScaleFactor
        let size = view.bounds.size
        view.takeSnapshot(with: nil) { image, error in
            guard let image, let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                finish(.failure(ABError(.engineError, "no snapshot: \(error?.localizedDescription ?? "none")")))
                return
            }
            let width = max(1, Int(size.width * scale)), height = max(1, Int(size.height * scale))
            guard
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else {
                finish(.failure(ABError(.engineError, "no snapshot context")))
                return
            }
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage(),
                let jpeg = NSBitmapImageRep(cgImage: scaled).representation(
                    using: .jpeg, properties: [.compressionFactor: 0.7])
            else {
                finish(.failure(ABError(.engineError, "no JPEG of the snapshot")))
                return
            }
            finish(.success(json(["data": jpeg.base64EncodedString()])))
        }
    }

    /// The cookies of the selected tab's host, from the session's own data store.
    private static func cookies(_ session: WebKitSession, _ finish: @escaping Finish) throws(ABError) {
        let host = try session.view().url?.host() ?? ""
        session.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            let matching = cookies.filter { cookie in
                let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
                return !host.isEmpty && (host == domain || host.hasSuffix("." + domain))
            }
            let rows: [[String: Any]] = matching.map { cookie in
                ["name": cookie.name, "value": cookie.value, "domain": cookie.domain,
                 "httpOnly": cookie.isHTTPOnly, "secure": cookie.isSecure]
            }
            finish(.success(json(["cookies": rows])))
        }
    }
}
