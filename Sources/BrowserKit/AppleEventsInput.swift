// macOS input for the apple_events engine: where the page is on screen, whether another window covers it, and mouse and
// key events posted as a person's input. Key tables and event posting follow mac-pilot 6965390 mac-cu-src/Accessibility.swift
// (see THIRD_PARTY_NOTICES.md); the page-to-screen mapping and the checks before input are new.
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ImageIO
import UniformTypeIdentifiers

/// A point of the page as a page script reports it: CSS pixels of the layout viewport, the viewport's size, pinch zoom,
/// and the page's URL (without fragment) and document identity.
struct PageViewport: Equatable {
    let x: Double, y: Double, width: Double, height: Double, scale: Double
    let url: String, document: String

    init(x: Double, y: Double, width: Double, height: Double, scale: Double = 1, url: String, document: String) {
        (self.x, self.y, self.width, self.height, self.scale, self.url, self.document) = (x, y, width, height, scale, url, document)
    }
    init(_ v: [String: Any]) throws {
        guard let x = v.dbl("x"), let y = v.dbl("y"), let width = v.dbl("width"), let height = v.dbl("height"), width > 0, height > 0,
              let url = v.str("url"), let document = v.str("document")
        else { throw BrowserError(.refused, "The page did not report where the element is.") }
        self.init(x: x, y: y, width: width, height: height, scale: v.dbl("scale") ?? 1, url: url, document: document)
    }
}

/// Where a page is on screen: the browser's process, its window (frame and window number, for screenshots), the frame
/// of the web area that shows the page (what the hit test finds there) and the frame of the page's viewport, in screen
/// points from the top left of the main display. The viewport is the web area unless the web area takes the document's
/// size (see `viewportOnScreen`).
struct ScreenTarget: Equatable {
    let pid: pid_t
    let window: CGRect
    let windowNumber: CGWindowID
    let webArea: CGRect
    let viewport: CGRect
    /// The accessibility element of the window, which tells it apart from another window with the same frame.
    let axWindow: AXUIElement?

    init(pid: pid_t, window: CGRect, windowNumber: CGWindowID, webArea: CGRect, viewport: CGRect? = nil, axWindow: AXUIElement? = nil) {
        (self.pid, self.window, self.windowNumber, self.webArea, self.viewport, self.axWindow) = (pid, window, windowNumber, webArea, viewport ?? webArea, axWindow)
    }

    /// The screen point of `page`'s point. Page points are CSS pixels from the top left of the layout viewport (the
    /// page scripts take them from getBoundingClientRect, which already subtracts the scroll position). The viewport's
    /// width and height must give the same page zoom (within 1%), and there must be no pinch zoom; otherwise BrowserHub
    /// cannot be sure of the point and refuses.
    func screenPoint(_ page: PageViewport) throws -> CGPoint {
        // viewportFits(page, viewport) states the same width/height rule for locate.
        let zoomX = viewport.width / page.width, zoomY = viewport.height / page.height
        guard abs(page.scale - 1) < 0.001 else {
            throw BrowserError(.refused, "The page is pinch-zoomed, so BrowserHub cannot place the pointer exactly. Reset the zoom first.")
        }
        guard zoomX > 0, abs(zoomX - zoomY) <= 0.01 * zoomX else {
            throw BrowserError(.refused, "The page's viewport (\(Int(page.width))×\(Int(page.height))) does not match its place on screen (\(Int(viewport.width))×\(Int(viewport.height))), so BrowserHub cannot place the pointer exactly.")
        }
        let point = CGPoint(x: viewport.minX + page.x * zoomX, y: viewport.minY + page.y * zoomY)
        guard viewport.contains(point) else { throw BrowserError(.refused, "The point is outside the page on screen.") }
        return point
    }
}

/// What takes a mouse event at a screen point, by the accessibility hit test, which follows the window server's own hit
/// testing (a window that lets clicks through, such as the Dock's full-screen layer, is not a hit): the app, and the
/// outermost web area that contains the hit, if any.
struct ScreenHit: Equatable {
    let pid: pid_t, owner: String, webArea: CGRect?
}

/// Whether the window that takes keys now is `target`'s window, from facts read by accessibility and the window server:
/// the front app, its focused window, and the on-screen window numbers of the target's app with the target's frame.
/// true only when the front app is the browser, the focused window is the target's own accessibility element and the
/// one window with that frame has the target's window number; false when another app or window is in front (also one
/// with the same frame); nil when it cannot tell, and the caller asks the browser instead.
func focusedWindowIsTarget(frontPID: pid_t?, focused: AXUIElement?, numbersWithFrame: [CGWindowID], target: ScreenTarget) -> Bool? {
    guard let frontPID, let window = target.axWindow else { return nil }
    guard frontPID == target.pid else { return false }
    guard let focused else { return nil }
    guard CFEqual(focused, window) else { return false }
    switch numbersWithFrame.count {
    case 0: return false  // the window moved or left the screen
    case 1: return numbersWithFrame[0] == target.windowNumber
    default: return nil  // two windows of the browser with this frame: the number does not tell them apart
    }
}

/// Refuses input at a point unless the hit there is the page of `target`: not another app's window, and not part of the
/// browser over the page (a dialog, menu, bubble or another window of the browser).
func checkUncovered(_ hit: ScreenHit?, target: ScreenTarget) throws {
    guard let hit else { throw BrowserError(.refused, "Nothing on screen takes input at the element. Show the browser window.") }
    guard hit.pid == target.pid else {
        throw BrowserError(.refused, "Another window (\(hit.owner.isEmpty ? "pid \(hit.pid)" : hit.owner)) covers the browser at the element, so BrowserHub sent no input. Move it away or bring the browser forward.")
    }
    guard let area = hit.webArea, abs(area.minX - target.webArea.minX) < 1, abs(area.minY - target.webArea.minY) < 1,
          abs(area.width - target.webArea.width) < 1, abs(area.height - target.webArea.height) < 1 else {
        throw BrowserError(.refused, "Part of the browser (a dialog, menu, bubble or another of its windows) covers the page at the element, so BrowserHub sent no input.")
    }
}

/// The input source decides how key events become text. An input method such as Korean or Chinese composes the keys
/// that BrowserHub sends into other characters, so typing is refused while one is selected.
func checkInputSource(asciiCapable: Bool, name: String) throws {
    guard asciiCapable else {
        throw BrowserError(.refused, "The keyboard input source is \(name), which composes typed keys into other characters. Switch to an ASCII input source such as ABC; BrowserHub types any text from there.")
    }
}

/// Virtual key codes of the US layout (mac-pilot 6965390). `enter` is Return, as a person presses it.
let namedKeys: [String: CGKeyCode] = [
    "return": 36, "enter": 36, "tab": 48, "space": 49, "backspace": 51, "delete": 117, "forwarddelete": 117, "escape": 53, "esc": 53,
    "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
]
let characterKeys = Dictionary(uniqueKeysWithValues: "asdfhgzxcv·bqweryt123465=97-80]ou[ip·lj'k;\\,/nm.··`"
    .enumerated().filter { $0.element != "·" }.map { ($0.element, CGKeyCode($0.offset)) })
/// Characters typed with shift on the US layout, and the key under them.
let shiftedCharacters: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("~!@#$%^&*()_+{}|:\"<>?", "`1234567890-=[]\\;',./"))
let modifierKeys: [String: (CGKeyCode, CGEventFlags)] = [
    "cmd": (55, .maskCommand), "command": (55, .maskCommand), "meta": (55, .maskCommand), "shift": (56, .maskShift),
    "alt": (58, .maskAlternate), "option": (58, .maskAlternate), "opt": (58, .maskAlternate), "ctrl": (59, .maskControl), "control": (59, .maskControl),
]

/// A key press: modifiers held in order, then the key with its code and the character it types.
struct KeyStroke: Equatable {
    let modifiers: [CGKeyCode], flags: CGEventFlags, code: CGKeyCode, text: String?

    /// `combination` as the key action takes it: "Enter", "shift+Tab", "cmd+a", "ArrowDown".
    init(_ combination: String) throws {
        var parts = combination.components(separatedBy: "+")
        if combination.hasSuffix("+") { parts = parts.dropLast(2) + ["+"] }
        let name = parts.removeLast(), lower = name.lowercased().replacingOccurrences(of: "arrow", with: "")
        var modifiers: [CGKeyCode] = [], flags = CGEventFlags()
        for m in parts where !m.isEmpty {
            guard let (code, flag) = modifierKeys[m.lowercased()] else { throw BrowserError(.invalidRequest, "Unknown modifier \"\(m)\" in \"\(combination)\". Use cmd, ctrl, alt or shift.") }
            modifiers.append(code); flags.insert(flag)
        }
        if let code = namedKeys[lower] {
            self.init(modifiers: modifiers, flags: flags, code: code, text: nil)
        } else if name.count == 1, let stroke = KeyStroke(character: Character(name)) {
            let shift = stroke.flags.contains(.maskShift) && !flags.contains(.maskShift)
            // With cmd or ctrl the key types no text: macOS reads the shortcut from the key code, as from a keyboard.
            self.init(modifiers: modifiers + (shift ? [56] : []), flags: flags.union(stroke.flags), code: stroke.code,
                      text: flags.contains(.maskCommand) || flags.contains(.maskControl) ? nil : stroke.text)
        } else {
            throw BrowserError(.invalidRequest, "Unknown key \"\(name)\". Use Enter, Tab, Escape, Backspace, Delete, Space, ArrowUp/Down/Left/Right, PageUp, PageDown, Home, End, F1–F12, or one character.")
        }
    }
    init(modifiers: [CGKeyCode], flags: CGEventFlags, code: CGKeyCode, text: String?) {
        (self.modifiers, self.flags, self.code, self.text) = (modifiers, flags, code, text)
    }
    /// The stroke that types `character`: its US key, with shift for capitals and shifted symbols, Return for a line
    /// break. Other characters are typed as their text on key 0, as macOS does for text that no key makes.
    init?(character: Character) {
        if character == "\n" || character == "\r\n" { self.init(modifiers: [], flags: [], code: 36, text: "\r"); return }
        if character == "\t" { self.init(modifiers: [], flags: [], code: 48, text: "\t"); return }
        if character == " " { self.init(modifiers: [], flags: [], code: 49, text: " "); return }
        let lower = Character(character.lowercased())
        if let code = characterKeys[character] { self.init(modifiers: [], flags: [], code: code, text: String(character)); return }
        if character.isUppercase, lower.isASCII, let code = characterKeys[lower] { self.init(modifiers: [56], flags: .maskShift, code: code, text: String(character)); return }
        if let base = shiftedCharacters[character], let code = characterKeys[base] { self.init(modifiers: [56], flags: .maskShift, code: code, text: String(character)); return }
        if character.isNewline { return nil }
        self.init(modifiers: [], flags: [], code: 0, text: String(character))
    }
}

/// One keyboard event of a stroke: its type, key code and the modifier flags it carries.
struct KeyEvent: Equatable {
    let type: CGEventType, code: CGKeyCode, flags: CGEventFlags
}

/// The events a person's keyboard makes for `stroke`: each modifier as a flagsChanged event that adds its flag, the key
/// down and up with every held flag, then the modifiers released in reverse, each flagsChanged removing its flag.
func keyEvents(_ stroke: KeyStroke) -> [KeyEvent] {
    var held = CGEventFlags(), events: [KeyEvent] = []
    let flag = { (code: CGKeyCode) in modifierKeys.values.first { $0.0 == code }?.1 ?? [] }
    for code in stroke.modifiers { held.insert(flag(code)); events.append(KeyEvent(type: .flagsChanged, code: code, flags: held)) }
    let keyFlags = held.union(stroke.flags)
    events += [KeyEvent(type: .keyDown, code: stroke.code, flags: keyFlags), KeyEvent(type: .keyUp, code: stroke.code, flags: keyFlags)]
    for code in stroke.modifiers.reversed() { held.remove(flag(code)); events.append(KeyEvent(type: .flagsChanged, code: code, flags: held)) }
    return events
}

/// Whether a text field's whole text is selected, from its accessibility selection: the range must start at 0 and
/// cover every character. An empty field counts as selected.
func wholeTextSelected(location: Int, length: Int, characters: Int) -> Bool { location == 0 && length == characters }

/// A text field's selection as accessibility or the page reports it: `location` and `length` in `characters`.
struct TextSelection: Equatable, CustomStringConvertible {
    let location: Int, length: Int, characters: Int
    var whole: Bool { wholeTextSelected(location: location, length: length, characters: characters) }
    var description: String { "\(location)+\(length)/\(characters)" }
}

/// The desktop that the apple_events engine sends input to. Every method refuses before posting when it cannot confirm
/// where the input goes.
protocol AppleDesktop: AnyObject {
    func pid(of bundleID: String) -> pid_t?
    /// The browser window and web area that show `page`.
    func locate(pid: pid_t, page: PageViewport) throws -> ScreenTarget
    /// Refuses when another window covers `point`; brings the browser to the front when it is not.
    /// Whether `target`'s window is its app's main window (AppleScript's front window) by accessibility element; false
    /// when it cannot tell.
    func isMainWindow(_ target: ScreenTarget) -> Bool
    /// Whether `target`'s window takes keys now (see `focusedWindowIsTarget`); nil when it cannot tell.
    func focusedWindowIsTarget(_ target: ScreenTarget) -> Bool?
    /// Brings the browser to the front when nothing covers `point`; true when it was not the front app before.
    @discardableResult func bringForward(_ target: ScreenTarget, at point: CGPoint) throws -> Bool
    func move(to point: CGPoint) throws
    /// Presses and releases the left button at `point` after checking again that nothing covers it.
    func click(at point: CGPoint, in target: ScreenTarget) throws
    /// Refuses typing that the input source would turn into other characters.
    func checkTyping(_ text: String) throws
    /// The selection of the focused text field of `pid`, by accessibility; nil when it cannot tell.
    func focusedTextSelection(pid: pid_t) -> TextSelection?
    /// Sets the selection of the focused text field of `pid` to its whole text by accessibility, as assistive software
    /// does; false when accessibility refuses.
    func selectFocusedText(pid: pid_t) -> Bool
    /// Posts `combination` to the front app, which must be `pid`.
    func key(_ combination: String, pid: pid_t) throws
    func type(_ text: String, pid: pid_t) throws
    /// A base64 JPEG of the browser window, at most 1280 points wide.
    func capture(_ target: ScreenTarget) throws -> String?
}

private func axAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
private func axFrame(_ element: AXUIElement) -> CGRect? {
    guard let p = axAttribute(element, kAXPositionAttribute), let s = axAttribute(element, kAXSizeAttribute),
          CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var origin = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &origin); AXValueGetValue(s as! AXValue, .cgSize, &size)
    return CGRect(origin: origin, size: size)
}
private func axElements(_ value: CFTypeRef?) -> [AXUIElement] { value as? [AXUIElement] ?? [] }
private func axElement(_ value: CFTypeRef?) -> AXUIElement? {
    value.flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
}
/// Whether a web area's width and height give the same page zoom for `page`'s viewport (within 1%).
func viewportFits(_ page: PageViewport, _ area: CGRect) -> Bool {
    let zoomX = area.width / page.width, zoomY = area.height / page.height
    return zoomX > 0 && abs(zoomX - zoomY) <= 0.01 * zoomX
}

/// Where the page's viewport is on screen, or nil when BrowserHub cannot tell. It is the web area when the web area's
/// size fits the viewport. Safari's web area takes the document's size when the document is wider than the window
/// (live-22: 3634×731 for a 1100×748 viewport, after a long line made the page scroll sideways); its parent scroll area
/// is then the part of the window that shows the page. The scroll area is used only when its size fits the viewport by
/// the same rule and it lies wholly inside the window.
func viewportOnScreen(_ page: PageViewport, webArea: CGRect, scrollArea: CGRect?, window: CGRect) -> CGRect? {
    if viewportFits(page, webArea) { return webArea }
    guard let scrollArea, viewportFits(page, scrollArea), window.insetBy(dx: -0.5, dy: -0.5).contains(scrollArea) else { return nil }
    return scrollArea
}

/// A page URL as BrowserHub compares it: no fragment, percent-decoded.
func comparableURL(_ text: String) -> String {
    let base = text.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? text
    return base.removingPercentEncoding ?? base
}

/// The real desktop: accessibility for window and web area frames, the hit test and the front app, the window server
/// for window numbers, and events posted at the HID level, where the user's own mouse and keyboard events enter.
final class MacDesktop: AppleDesktop {
    func pid(of bundleID: String) -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }?.processIdentifier
    }

    private func requireAccess() throws {
        guard AXIsProcessTrusted() else {
            throw BrowserError(.refused, "BrowserHub needs Accessibility permission to find the page on screen. The user turns on the app that runs BrowserHub in System Settings > Privacy & Security > Accessibility.")
        }
    }

    private func frontmostPID() -> pid_t? {
        var pid: pid_t = 0
        guard let app = axElement(axAttribute(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute)), AXUIElementGetPid(app, &pid) == .success else { return nil }
        return pid
    }

    /// The window numbers of `pid`'s on-screen windows with this frame, front to back.
    private func windowNumbers(pid: pid_t, frame: CGRect) -> [CGWindowID] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { w -> CGWindowID? in
            guard (w[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid, let number = w[kCGWindowNumber as String] as? Int,
                  (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) == frame else { return nil }
            return CGWindowID(number)
        }
    }
    private func windowNumber(pid: pid_t, frame: CGRect) -> CGWindowID? { windowNumbers(pid: pid, frame: frame).first }

    func isMainWindow(_ target: ScreenTarget) -> Bool {
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 2)
        guard let window = target.axWindow, let main = axElement(axAttribute(app, kAXMainWindowAttribute)) else { return false }
        return CFEqual(main, window)
    }

    func focusedWindowIsTarget(_ target: ScreenTarget) -> Bool? {
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 2)
        return BrowserKit.focusedWindowIsTarget(frontPID: frontmostPID(), focused: axElement(axAttribute(app, kAXFocusedWindowAttribute)),
                                                numbersWithFrame: windowNumbers(pid: target.pid, frame: target.window), target: target)
    }

    /// When the accessibility hit test has no answer: the app of the front normal window at `point`, by its owner only
    /// (BrowserHub reads no window title). It has no web area, so it never passes as the page.
    private func windowOwner(at point: CGPoint) -> ScreenHit? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.lazy.compactMap { w -> ScreenHit? in
            guard w[kCGWindowLayer as String] as? Int == 0, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let pid = w[kCGWindowOwnerPID as String] as? Int,
                  let bounds = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  bounds.contains(point) else { return nil }
            return ScreenHit(pid: pid_t(pid), owner: w[kCGWindowOwnerName as String] as? String ?? "", webArea: nil)
        }.first
    }

    private func hit(at point: CGPoint) -> ScreenHit? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 2)
        var element: AXUIElement?, pid: pid_t = 0
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success, let element,
              AXUIElementGetPid(element, &pid) == .success else { return windowOwner(at: point) }
        var node: AXUIElement? = element, area: CGRect?
        for _ in 0..<128 {
            guard let current = node else { break }
            if axAttribute(current, kAXRoleAttribute) as? String == "AXWebArea" { area = axFrame(current) }
            if axAttribute(current, kAXRoleAttribute) as? String == kAXWindowRole as String { break }
            node = axElement(axAttribute(current, kAXParentAttribute))
        }
        return ScreenHit(pid: pid, owner: NSRunningApplication(processIdentifier: pid)?.localizedName ?? "", webArea: area)
    }

    /// The top-level web areas of `window` (not those inside another web area), breadth first.
    private func webAreas(in window: AXUIElement) -> [AXUIElement] {
        var queue: [(AXUIElement, Int)] = [(window, 0)], found: [AXUIElement] = [], visited = 0
        while !queue.isEmpty, visited < 2000 {
            let (node, depth) = queue.removeFirst(); visited += 1
            if axAttribute(node, kAXRoleAttribute) as? String == "AXWebArea" { found.append(node); continue }
            if depth < 16 { queue += axElements(axAttribute(node, kAXChildrenAttribute)).map { ($0, depth + 1) } }
        }
        return found
    }

    func locate(pid: pid_t, page: PageViewport) throws -> ScreenTarget {
        try requireAccess()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 3)
        var windows = axElements(axAttribute(app, kAXWindowsAttribute))
        if let main = axElement(axAttribute(app, kAXMainWindowAttribute)) { windows.removeAll { CFEqual($0, main) }; windows.insert(main, at: 0) }
        let wanted = comparableURL(page.url)
        for window in windows where (axAttribute(window, kAXMinimizedAttribute) as? Bool) != true {
            guard let frame = axFrame(window) else { continue }
            let matches = webAreas(in: window).compactMap { area -> (AXUIElement, CGRect)? in
                let url = axAttribute(area, "AXURL").map { ($0 as? URL)?.absoluteString ?? "\($0)" }
                guard let url, comparableURL(url) == wanted, let rect = axFrame(area), rect.width > 0, rect.height > 0 else { return nil }
                return (area, rect)
            }
            guard let (element, area) = matches.first else { continue }
            guard matches.count == 1 else { throw BrowserError(.refused, "The page is shown more than once in its window, so BrowserHub cannot tell where to click.") }
            let parent = axElement(axAttribute(element, kAXParentAttribute))
            let scrollArea = parent.flatMap { axAttribute($0, kAXRoleAttribute) as? String == kAXScrollAreaRole as String ? axFrame($0) : nil }
            guard let viewport = viewportOnScreen(page, webArea: area, scrollArea: scrollArea, window: frame) else {
                // Diagnosis: frames only (no title, URL or text) of the window and of every top-level web area in it.
                let text = { (r: CGRect) in "\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))×\(Int(r.height))" }
                let all = webAreas(in: window).compactMap(axFrame).map(text)
                // The web area's parents up to the window: role, subrole and frame only.
                var parents: [String] = [], node = axElement(axAttribute(element, kAXParentAttribute))
                while let parent = node, parents.count < 12 {
                    let role = axAttribute(parent, kAXRoleAttribute) as? String ?? "?", sub = axAttribute(parent, kAXSubroleAttribute) as? String
                    parents.append("\(role)\(sub.map { "/" + $0 } ?? "") \(axFrame(parent).map(text) ?? "?")")
                    if role == kAXWindowRole as String { break }
                    node = axElement(axAttribute(parent, kAXParentAttribute))
                }
                throw BrowserError(.refused, "The page's viewport (\(Int(page.width))×\(Int(page.height))) does not match its place on screen (\(Int(area.width))×\(Int(area.height))), so BrowserHub cannot place the pointer exactly. [window \(text(frame)); web areas \(all.count): \(all.joined(separator: "; ")); parents: \(parents.joined(separator: " < "))]")
            }
            guard let number = windowNumber(pid: pid, frame: frame) else {
                throw BrowserError(.refused, "The browser window is not on screen (minimized, hidden or in another Space). Show it.")
            }
            return ScreenTarget(pid: pid, window: frame, windowNumber: number, webArea: area, viewport: viewport, axWindow: window)
        }
        throw BrowserError(.refused, "BrowserHub cannot find this page on screen (\(wanted.prefix(80))). Show its window; a minimized or hidden window takes no input.")
    }

    @discardableResult func bringForward(_ target: ScreenTarget, at point: CGPoint) throws -> Bool {
        var displays: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 0, nil, &displays) == .success, displays > 0 else {
            throw BrowserError(.refused, "The element is off every display. Move the browser window onto a display.")
        }
        try checkUncovered(hit(at: point), target: target)
        guard frontmostPID() != target.pid else { return false }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(target.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        for _ in 0..<40 where frontmostPID() != target.pid { usleep(25_000) }
        guard frontmostPID() == target.pid else { throw BrowserError(.refused, "The browser did not come to the front, so BrowserHub sent no input.") }
        usleep(100_000)
        try checkUncovered(hit(at: point), target: target)
        return true
    }

    private func post(_ event: CGEvent?) throws {
        guard CGPreflightPostEventAccess() else {
            throw BrowserError(.refused, "BrowserHub may not post input events. The user turns on the app that runs BrowserHub in System Settings > Privacy & Security > Accessibility.")
        }
        guard let event else { throw BrowserError(.browser, "Could not make an input event.") }
        event.post(tap: .cghidEventTap)
    }

    func move(to point: CGPoint) throws {
        try post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
        usleep(50_000)
    }

    func click(at point: CGPoint, in target: ScreenTarget) throws {
        try checkUncovered(hit(at: point), target: target)
        guard frontmostPID() == target.pid else { throw BrowserError(.refused, "Another app came to the front, so BrowserHub did not click.") }
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
            try post(event)
            usleep(type == .leftMouseDown ? 60_000 : 30_000)
        }
    }

    func checkTyping(_ text: String) throws {
        guard !text.isEmpty, let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
        func property(_ key: CFString) -> AnyObject? {
            TISGetInputSourceProperty(source, key).map { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() }
        }
        try checkInputSource(asciiCapable: (property(kTISPropertyInputSourceIsASCIICapable) as? Bool) ?? true,
                             name: property(kTISPropertyLocalizedName) as? String ?? "an input method")
    }

    /// Key events come from the HID system state, as a keyboard's do, so the event carries the keyboard type that
    /// macOS uses to turn a key code into the shortcut's character (menu key equivalents such as cmd+a).
    private let keySource = CGEventSource(stateID: .hidSystemState)

    private func send(_ stroke: KeyStroke, pid: pid_t) throws {
        guard frontmostPID() == pid else { throw BrowserError(.refused, "The browser is not the front app, so BrowserHub sent no key.") }
        for planned in keyEvents(stroke) {
            let event = CGEvent(keyboardEventSource: keySource, virtualKey: planned.code, keyDown: planned.type != .keyUp)
            event?.type = planned.type
            event?.flags = planned.flags
            if planned.type != .flagsChanged, let text = stroke.text {
                let u = Array(text.utf16); event?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
            }
            try post(event); usleep(8_000)
        }
    }

    func selectFocusedText(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2)
        guard let field = axElement(axAttribute(app, kAXFocusedUIElementAttribute)),
              let characters = axAttribute(field, kAXNumberOfCharactersAttribute) as? Int else { return false }
        var range = CFRange(location: 0, length: characters)
        guard let value = AXValueCreate(.cfRange, &range) else { return false }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    func focusedTextSelection(pid: pid_t) -> TextSelection? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2)
        guard let field = axElement(axAttribute(app, kAXFocusedUIElementAttribute)),
              let rangeValue = axAttribute(field, kAXSelectedTextRangeAttribute), CFGetTypeID(rangeValue) == AXValueGetTypeID(),
              let characters = axAttribute(field, kAXNumberOfCharactersAttribute) as? Int else { return nil }
        var range = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &range) else { return nil }
        return TextSelection(location: range.location, length: range.length, characters: characters)
    }

    func key(_ combination: String, pid: pid_t) throws { try send(try KeyStroke(combination), pid: pid) }

    func type(_ text: String, pid: pid_t) throws {
        for (typed, character) in text.enumerated() {
            guard let stroke = KeyStroke(character: character) else { continue }
            do { try send(stroke, pid: pid) }
            catch let error as BrowserError where error.kind == .refused {
                throw BrowserError(.refused, "Typing stopped after \(typed) of \(text.count) characters: \(error.message)")
            }
        }
    }

    func capture(_ target: ScreenTarget) throws -> String? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("browserhub-\(getpid())-window.png")
        defer { try? FileManager.default.removeItem(at: file) }
        guard runTool("/usr/sbin/screencapture", ["-l", String(target.windowNumber), "-x", "-o", "-t", "png", file.path], timeout: 10).status == 0,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil) else {
            throw BrowserError(.refused, "No screenshot of the browser window. It needs Screen Recording permission: the user turns on the app that runs BrowserHub in System Settings > Privacy & Security > Screen & System Audio Recording.")
        }
        let maxPixels = Int(min(1280, target.window.width).rounded())
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                         kCGImageSourceThumbnailMaxPixelSize: max(maxPixels, Int(target.window.height * Double(maxPixels) / max(target.window.width, 1)))] as CFDictionary)
        else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? (out as Data).base64EncodedString() : nil
    }
}
