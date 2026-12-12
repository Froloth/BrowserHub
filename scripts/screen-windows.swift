// Counts the on-screen normal windows (layer 0) of Chrome and Safari from the window server, for the BH-3 live check.
// It reads only each window's owner and size, never a title. AppleScript misses some windows (Chrome's profile picker),
// so the check counts these too.
// Prints: {"Google Chrome": [[w, h], ...], "Safari": [[w, h], ...]}
import CoreGraphics
import Foundation

var out: [String: [[Int]]] = ["Google Chrome": [], "Safari": []]
for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] {
    guard let owner = w[kCGWindowOwnerName as String] as? String, out[owner] != nil, w[kCGWindowLayer as String] as? Int == 0,
          let bounds = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { continue }
    out[owner]!.append([Int(bounds.width), Int(bounds.height)])
}
print(String(data: try JSONSerialization.data(withJSONObject: out, options: .sortedKeys), encoding: .utf8)!)
