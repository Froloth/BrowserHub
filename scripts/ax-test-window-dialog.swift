// Whether a dialog shows in or over one test window of an app, by accessibility, for the BH-3 live check.
// Usage: ax-test-window-dialog <pid> <x> <y> <width> <height>
// The test window is the one window of <pid> whose frame is the given frame (the live check sets it). Only roles,
// subroles and frames are read, never a title, value or text, and only of that window and of windows over it.
import ApplicationServices
import Foundation

let a = CommandLine.arguments.dropFirst().compactMap { Double($0) }
guard a.count == 5 else { print(#"{"error": "usage"}"#); exit(2) }
let pid = pid_t(a[0]), frame = CGRect(x: a[1], y: a[2], width: a[3], height: a[4])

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
func isDialog(_ e: AXUIElement) -> Bool {
    let role = attribute(e, kAXRoleAttribute) as? String, subrole = attribute(e, kAXSubroleAttribute) as? String
    return role == kAXSheetRole || role == "AXDialog" || subrole == kAXDialogSubrole || subrole == kAXSystemDialogSubrole
}
func near(_ r: CGRect, _ s: CGRect) -> Bool {
    abs(r.minX - s.minX) <= 2 && abs(r.minY - s.minY) <= 2 && abs(r.width - s.width) <= 2 && abs(r.height - s.height) <= 2
}

let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 2)
let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement]
guard let windows else { print(#"{"error": "accessibility did not answer for the app's windows"}"#); exit(0) }
let frames = windows.map(frameOf)
guard let index = frames.firstIndex(where: { $0.map { near($0, frame) } ?? false }) else {
    print(#"{"test window": "not found by its frame"}"#); exit(0)
}
// Dialog windows of the app whose center lies over the test window.
let over = zip(windows, frames).filter { w, f in
    !(f.map { near($0, frame) } ?? true) && isDialog(w) && (f.map { frame.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false)
}.count
// Dialogs inside the test window: a breadth-first walk over at most 5000 elements.
var queue = [windows[index]], checked = 0, inside = 0
while !queue.isEmpty && checked < 5000 {
    let e = queue.removeFirst(); checked += 1
    if checked > 1 && isDialog(e) { inside += 1 }
    queue += attribute(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
}
print(#"{"test window": "found", "dialog windows over it": \#(over), "dialogs inside it": \#(inside), "elements checked": \#(checked)\#(queue.isEmpty ? "" : #", "walk": "cut at 5000""#)}"#)
