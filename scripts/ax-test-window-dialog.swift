// Accessibility facts about one test window of an app, for the BH-3 live check.
// Usage: ax-test-window-dialog <pid> <x> <y> <width> <height> [dialogs | web-areas | text <prefix>]
// The test window is the one window of <pid> whose frame is the given frame (the live check sets it).
//   dialogs (default)  dialogs in the test window and dialog windows over it, with their role, subrole and size only.
//   web-areas          the frames of the test window's top-level web areas and of each one's parents up to the window
//                      (roles and frames only).
//   text <prefix>      the value of the first static text in the test window that starts with <prefix>. Used only on
//                      the check's own page (Tests/Fixtures/signals.html) to read its signal line without JavaScript.
// Nothing of any other window is read beyond its frame, role and subrole: no title, URL or text.
import ApplicationServices
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
let numbers = args.prefix(5).compactMap { Double($0) }
guard numbers.count == 5 else { print(#"{"error": "usage"}"#); exit(2) }
let pid = pid_t(numbers[0]), frame = CGRect(x: numbers[1], y: numbers[2], width: numbers[3], height: numbers[4])
let mode = args.count > 5 ? args[5] : "dialogs"

func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}
func frameOf(_ e: AXUIElement) -> CGRect? {
    guard let p = attribute(e, kAXPositionAttribute), let s = attribute(e, kAXSizeAttribute) else { return nil }
    var o = CGPoint.zero, z = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &o); AXValueGetValue(s as! AXValue, .cgSize, &z)
    return CGRect(origin: o, size: z)
}
func role(_ e: AXUIElement) -> String { attribute(e, kAXRoleAttribute) as? String ?? "?" }
func subrole(_ e: AXUIElement) -> String { attribute(e, kAXSubroleAttribute) as? String ?? "" }
func box(_ r: CGRect?) -> [Int] { r.map { [Int($0.minX), Int($0.minY), Int($0.width), Int($0.height)] } ?? [] }
func isDialog(_ e: AXUIElement) -> Bool {
    let r = role(e), s = subrole(e)
    return r == kAXSheetRole || r == "AXDialog" || s == kAXDialogSubrole || s == kAXSystemDialogSubrole
}
func near(_ r: CGRect, _ s: CGRect) -> Bool {
    abs(r.minX - s.minX) <= 2 && abs(r.minY - s.minY) <= 2 && abs(r.width - s.width) <= 2 && abs(r.height - s.height) <= 2
}
func emit(_ object: Any) -> Never {
    print(String(data: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), encoding: .utf8)!)
    exit(0)
}
func walk(_ root: AXUIElement, limit: Int = 5000, _ visit: (AXUIElement, Int) -> Bool) -> Int {
    var queue = [root], checked = 0
    while !queue.isEmpty && checked < limit {
        let e = queue.removeFirst(); checked += 1
        if !visit(e, checked) { continue }
        queue += attribute(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    return checked
}

let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 2)
guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { emit(["error": "accessibility did not answer for the app's windows"]) }
let frames = windows.map(frameOf)
guard let index = frames.firstIndex(where: { $0.map { near($0, frame) } ?? false }) else { emit(["test window": "not found by its frame"]) }
let window = windows[index]

switch mode {
case "web-areas":
    var areas: [[String: Any]] = []
    _ = walk(window) { e, _ in
        guard role(e) == "AXWebArea" else { return true }
        var chain: [[String: Any]] = [], node = attribute(e, kAXParentAttribute)
        while let p = node, CFGetTypeID(p) == AXUIElementGetTypeID(), chain.count < 12 {
            let parent = p as! AXUIElement
            chain.append(["role": role(parent), "subrole": subrole(parent), "frame": box(frameOf(parent))])
            if role(parent) == kAXWindowRole as String { break }
            node = attribute(parent, kAXParentAttribute)
        }
        // WebKit's loading state of the page (Safari has no AppleScript 'loading'); absent where the browser has none.
        var area: [String: Any] = ["frame": box(frameOf(e)), "parents": chain]
        if let loaded = attribute(e, "AXLoaded") as? Bool { area["loaded"] = loaded }
        if let progress = attribute(e, "AXLoadingProgress") as? Double { area["loading progress"] = progress }
        areas.append(area)
        return false  // not inside another web area
    }
    emit(["test window": box(frames[index]), "web areas": areas])
case "text":
    guard args.count > 6 else { emit(["error": "text needs a prefix"]) }
    var found: String?
    _ = walk(window) { e, _ in
        if found != nil { return false }
        if role(e) == kAXStaticTextRole as String, let v = attribute(e, kAXValueAttribute) as? String, v.hasPrefix(args[6]) { found = v; return false }
        return true
    }
    emit(["text": found.map { $0 as Any } ?? NSNull()])
default:
    // Dialog windows of the app whose center lies over the test window, and dialogs inside the test window. A minimized
    // window covers nothing: it is listed with "minimized" but not counted (live-22 counted the user's minimized
    // 1920×1004 Safari window, whose subrole is AXDialog).
    let listed = zip(windows, frames).filter { w, f in
        !(f.map { near($0, frame) } ?? true) && isDialog(w) && (f.map { frame.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false)
    }.map { w, f in ["role": role(w), "subrole": subrole(w), "size": box(f).suffix(2).map { $0 },
                     "minimized": attribute(w, kAXMinimizedAttribute) as? Bool ?? false] as [String: Any] }
    let over = listed.filter { $0["minimized"] as? Bool != true }
    var inside: [[String: Any]] = []
    let checked = walk(window) { e, n in
        if n > 1 && isDialog(e) { inside.append(["role": role(e), "subrole": subrole(e), "size": box(frameOf(e)).suffix(2).map { $0 }]) }
        return true
    }
    emit(["test window": "found", "dialog windows over it": over.count, "dialogs inside it": inside.count, "elements checked": checked,
          "over": listed, "inside": inside])
}
