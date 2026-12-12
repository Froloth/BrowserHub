import AppKit
public import BrowserKit
import SwiftUI

@MainActor
public enum BrowserMenu {
    public static func run(activity: DaemonActivity, version: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let controller = MenuController(activity: activity, version: version)
        withExtendedLifetime(controller) { app.run() }
        exit(0)
    }
}

@MainActor
private final class MenuController: NSObject, NSPopoverDelegate {
    private let activity: DaemonActivity
    private let version: String
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()

    init(activity: DaemonActivity, version: String) {
        self.activity = activity
        self.version = version
        super.init()
        let button = status.button
        button?.image = NSImage(systemSymbolName: "globe", accessibilityDescription: "BrowserHub")
        button?.setAccessibilityLabel("BrowserHub")
        button?.toolTip = "BrowserHub \(version)"
        button?.target = self
        button?.action = #selector(toggle)
        popover.behavior = .transient
        // Finish dismissal synchronously so a quick second click after Escape opens a fresh panel.
        popover.animates = false
        popover.delegate = self
    }

    @objc private func toggle() {
        guard let button = status.button, let screen = button.window?.screen ?? NSScreen.main else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        // Start at the compact design size. Expanded content grows up to the available work area, then scrolls.
        let visible = screen.visibleFrame.insetBy(dx: 16, dy: 24)
        let width = min(342, visible.width)
        let panel = MenuPanel(activity: activity, version: version) { [weak popover] height in
            popover?.contentSize = NSSize(width: width, height: min(ceil(height), visible.height))
        }
        let host = NSHostingController(rootView: panel)
        host.sizingOptions = []
        popover.contentViewController = host
        popover.contentSize = NSSize(width: width, height: min(394, visible.height))
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        host.view.window?.makeKey()
    }

    func popoverDidClose(_: Notification) {
        popover.contentViewController = nil
    }
}
