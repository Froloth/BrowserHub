// Counts the on-screen normal windows (layer 0) of Chrome and Safari from the window server, for the BH-3 live check.
// It reads only each window's owner and size, never a title. AppleScript misses some windows (Chrome's profile picker),
// so the check counts these too.
// It also reports whether the keyboard input source is ASCII-capable (its localized name too), which typing needs.
// Prints: {"Google Chrome": [[w, h], ...], "Safari": [[w, h], ...], "input source": {"ascii": true, "name": "ABC"}}
import Carbon
import CoreGraphics
import Foundation

var out: [String: Any] = [:]
var sizes: [String: [[Int]]] = ["Google Chrome": [], "Safari": []]
for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] {
    guard let owner = w[kCGWindowOwnerName as String] as? String, sizes[owner] != nil, w[kCGWindowLayer as String] as? Int == 0,
          let bounds = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { continue }
    sizes[owner]!.append([Int(bounds.width), Int(bounds.height)])
}
for (owner, list) in sizes { out[owner] = list }
let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
func property(_ key: CFString) -> AnyObject? {
    TISGetInputSourceProperty(source, key).map { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() }
}
out["input source"] = ["ascii": (property(kTISPropertyInputSourceIsASCIICapable) as? Bool) ?? true,
                       "name": property(kTISPropertyLocalizedName) as? String ?? "?"]
print(String(data: try JSONSerialization.data(withJSONObject: out, options: .sortedKeys), encoding: .utf8)!)
