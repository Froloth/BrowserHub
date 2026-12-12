import Foundation

/// An engine that the daemon's extension adds to the `browser` tool, such as `automated_chrome`. BrowserKit knows it
/// only by name: the extension owns its browser and serializes its own calls, so the daemon's shared engine lock does
/// not cover it.
public protocol HostedEngine: AnyObject {
    /// The queue resource that a write action of this call takes, for example "browser:automated_chrome/default".
    func resource(_ args: [String: Any]) -> String
    /// The engine for one call. Throws before anything is sent when the call may not run, for example while a person
    /// controls the browser.
    func engine(action: String, args: [String: Any]) throws -> BrowserEngine
    /// Runs after `action` succeeded. Throws when the page now waits for a person (a CAPTCHA or a human check).
    func finished(action: String, args: [String: Any]) throws
    /// A line put before every result of this engine, or nil.
    func label(_ args: [String: Any]) -> String?
    /// The text of a successful `quit`.
    func quitText(_ args: [String: Any]) -> String
}
