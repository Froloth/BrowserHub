public import TerminalUI

/// How a key moves or closes the help overlay.
private enum HelpMotion: Sendable {
    case lines(Int)
    case pages(Int)
    case top
    case bottom
    case close
}

/// The help overlay, `Ctrl+L`, and the guard that keeps Kitty images off a terminal that cannot show them.
extension BrowserTUIState {
    /// The status of `:graphics kitty` on a terminal that did not look able to draw Kitty images.
    public static let kittyUnsupportedWarning = "terminal lacks Kitty graphics; run :graphics kitty --force"

    private static let helpKeys: [KeyEquivalent: HelpMotion] = [
        .escape: .close, .character("?"): .close, .character("q"): .close,
        .character("j"): .lines(1), .downArrow: .lines(1), .character("k"): .lines(-1), .upArrow: .lines(-1),
        .space: .pages(1), .pageDown: .pages(1), .pageUp: .pages(-1),
        .character("g"): .top, .home: .top, .character("G"): .bottom, .end: .bottom
    ]

    /// `Ctrl+L`, which clears the terminal and paints it again everywhere but in pixel insert mode.
    public static func isRedrawKey(_ press: TerminalUI.KeyPress) -> Bool {
        press.key == .character("l") && press.modifiers == .control
    }

    /// The highest help line that can be at the top of the overlay and still fill it.
    public var helpMaxScrollTop: Int {
        max(0, TUIHelp.lines.count - max(1, helpViewportHeight))
    }

    /// `?` or `:help`: shows the overlay from its first line.
    public mutating func openHelp() {
        isShowingHelp = true
        helpScrollTop = 0
        status = ""
    }

    /// Takes the lines the help overlay shows at once.
    public mutating func setHelpViewport(height: Int) {
        helpViewportHeight = max(1, height)
        helpScrollTop = min(helpScrollTop, helpMaxScrollTop)
    }

    /// A key while the overlay is open. It scrolls or closes the overlay and never reaches the page,
    /// the prompt or the daemon.
    mutating func handleHelpKey(_ press: TerminalUI.KeyPress) -> TUIKeyOutcome {
        guard press.modifiers.subtracting(.shift).isEmpty else { return .handled() }
        let isShiftSpace = press.key == .space && press.modifiers.contains(.shift)
        switch isShiftSpace ? HelpMotion.pages(-1) : Self.helpKeys[press.key] {
        case .close:
            isShowingHelp = false
        case .lines(let count):
            scrollHelp(to: helpScrollTop + count)
        case .pages(let count):
            scrollHelp(to: helpScrollTop + count * max(1, helpViewportHeight - 1))
        case .top:
            scrollHelp(to: 0)
        case .bottom:
            scrollHelp(to: helpMaxScrollTop)
        case nil:
            break
        }
        return .handled()
    }

    private mutating func scrollHelp(to top: Int) {
        helpScrollTop = min(max(0, top), helpMaxScrollTop)
    }

    /// `:graphics`. Kitty images on a terminal that did not look able to show them need `--force`:
    /// without it nothing changes and the status says how to insist.
    public mutating func requestGraphics(_ next: TerminalGraphicsProtocol, force: Bool) -> [BrowserTUIIntent] {
        if next == .kitty, !force, detectedGraphics == .halfBlock, graphics != .kitty {
            status = Self.kittyUnsupportedWarning
            return []
        }
        return setGraphics(next)
    }
}
