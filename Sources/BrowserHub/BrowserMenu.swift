public import AppKit
public import BrowserKit

@MainActor
public final class BrowserMenu: NSObject, NSMenuDelegate {
    private let activity: DaemonActivity
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let content = MenuContent(korean: Locale.preferredLanguages.first?.hasPrefix("ko") == true)
    private var timer: Timer?
    private var previousRows: [String] = []

    public static func run(activity: DaemonActivity, version: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let controller = BrowserMenu(activity: activity, version: version)
        withExtendedLifetime(controller) { app.run() }
        exit(0)
    }

    private init(activity: DaemonActivity, version: String) {
        self.activity = activity
        super.init()
        let title = "BrowserHub \(version)"
        status.button?.image = NSImage(systemSymbolName: "globe", accessibilityDescription: "BrowserHub")
        status.button?.setAccessibilityLabel("BrowserHub")
        status.button?.toolTip = title
        let menu = NSMenu(title: "BrowserHub")
        menu.delegate = self
        menu.autoenablesItems = false
        menu.addItem(.sectionHeader(title: title))
        menu.addItem(.separator())
        status.menu = menu
    }

    public func menuWillOpen(_ menu: NSMenu) {
        let text = content.text
        while menu.numberOfItems > 2 { menu.removeItem(at: 2) }
        previousRows = []
        refresh(menu)
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: text("Apple Events Permissions", "Apple 이벤트 권한")))
        let input = AXIsProcessTrusted() && CGPreflightPostEventAccess()
        permission(menu, text("Accessibility", "손쉬운 사용"), "hand.raised", input, #selector(accessibilitySettings))
        permission(menu, text("Screen Recording", "화면 기록"), "record.circle",
                   CGPreflightScreenCaptureAccess(), #selector(screenSettings))
        add(menu, text("Automation by Browser…", "브라우저별 자동화…"), "gearshape", #selector(automationSettings))
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: text("Chrome Extension", "Chrome 확장 프로그램")))
        let flags = ExtensionEngines().profileConnections().map(\.compatible)
        add(menu, content.profiles(flags), flags.contains(true) ? "link" : "link.badge.plus")
        add(menu, text("Set Up Extension…", "확장 프로그램 설정…"), "puzzlepiece.extension", #selector(setup))
        menu.addItem(.separator())
        add(menu, text("Quit BrowserHub", "BrowserHub 종료"), "power", #selector(quit), key: "q")

        // Tracking mode only. No polling or permission probes while the menu is closed.
        timer = Timer(timeInterval: 0.4, target: self, selector: #selector(update), userInfo: nil, repeats: true)
        if let timer { RunLoop.main.add(timer, forMode: .eventTracking) }
    }

    public func menuDidClose(_: NSMenu) {
        timer?.invalidate()
        timer = nil
    }

    @objc private func update() {
        if let menu = status.menu { refresh(menu) }
    }

    private func refresh(_ menu: NSMenu) {
        let snapshot = activity.queue.snapshot()
        let sessions = activity.sessions
        let rows = content.rows(sessions: sessions, holders: snapshot.holders, queues: snapshot.queues)
        guard rows != previousRows else { return }
        for _ in previousRows { menu.removeItem(at: 2) }
        for (index, title) in rows.enumerated() {
            let header = index == 0 || index == sessions.count + 1
            let item = header ? NSMenuItem.sectionHeader(title: title)
                : NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            item.setAccessibilityLabel(title)
            menu.insertItem(item, at: index + 2)
        }
        previousRows = rows
    }

    private func add(_ menu: NSMenu, _ title: String, _ icon: String, _ action: Selector? = nil, key: String = "") {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        item.target = self
        item.isEnabled = action != nil
        item.setAccessibilityLabel(title)
    }

    private func permission(_ menu: NSMenu, _ title: String, _ icon: String, _ allowed: Bool, _ action: Selector) {
        let state = allowed ? content.text("Allowed", "허용됨") : content.text("Review", "권한 확인")
        add(menu, "\(title) · \(state)…", allowed ? "checkmark.circle" : icon, action)
    }

    private func settings(_ name: String) {
        let prefix = "x-apple.systempreferences:com.apple.preference.security?Privacy_"
        if let url = URL(string: prefix + name) { NSWorkspace.shared.open(url) }
    }

    @objc private func accessibilitySettings() { settings("Accessibility") }
    @objc private func screenSettings() { settings("ScreenCapture") }
    @objc private func automationSettings() { settings("Automation") }

    @objc private func setup() {
        let text = content.text
        let alert = NSAlert()
        alert.messageText = text("Connect BrowserHub to Chrome", "Chrome에 BrowserHub 연결")
        alert.informativeText = text("""
        1. Run install-extension.command from the folder below to register this app as Chrome’s host.
        2. Open chrome://extensions and enable Developer mode.
        3. Choose Load unpacked and select the folder printed in Terminal. If already loaded, reload the extension.
        """, """
        1. 아래 폴더에서 install-extension.command를 실행해 이 앱을 Chrome 호스트로 등록하세요.
        2. chrome://extensions에서 개발자 모드를 켜세요.
        3. 압축해제된 확장 프로그램 로드를 누르고 터미널에 표시된 폴더를 선택하세요. 이미 설치했다면 확장 프로그램을 새로고침하세요.
        """)
        alert.addButton(withTitle: text("Show Installer", "설치 파일 보기"))
        alert.addButton(withTitle: text("Cancel", "취소"))
        if alert.runModal() == .alertFirstButtonReturn,
           let installer = Bundle.main.url(forResource: "install-extension", withExtension: "command") {
            NSWorkspace.shared.activateFileViewerSelecting([installer])
        }
    }

    @objc private func quit() {
        // Let the daemon close its owned browsers and unlink its socket.
        // DispatchSource observes process-directed signals. A thread-directed raise is ignored.
        kill(getpid(), SIGTERM)
    }
}
