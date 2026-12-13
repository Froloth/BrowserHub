import ABCore
public import TerminalUI

/// The keyboard and the mouse of the pixel view: `i` sends every key to the page, the left button
/// presses, drags and releases as the hand does, the right and middle buttons click, and the wheel scrolls.
extension BrowserTUIState {
    public static let pixelInsertBanner =
        "PIXEL INSERT ▸ keys go straight to page [redacted] · Esc or Ctrl+] exits"

    private static let namedKeys: [KeyEquivalent: String] = [
        .return: "Enter", .tab: "Tab", .delete: "Backspace", .deleteForward: "Delete", .space: "Space",
        .upArrow: "ArrowUp", .downArrow: "ArrowDown", .leftArrow: "ArrowLeft", .rightArrow: "ArrowRight",
        .home: "Home", .end: "End", .pageUp: "PageUp", .pageDown: "PageDown", .escape: "Escape"
    ]

    // MARK: - Insert mode

    /// `i` in the pixel view. Needs the lease, since every key then acts on the page.
    mutating func enterPixelInsert() -> [BrowserTUIIntent] {
        guard lease.isHeldHere else {
            status = Self.takeoverHint
            return []
        }
        prompt = .pixelInsert
        promptText = ""
        status = ""
        return []
    }

    /// A key in pixel insert mode. Escape and Control+] leave it; every other key goes to the page at
    /// once. Nothing typed is kept, drawn, or put in the status line.
    mutating func handlePixelInsertKey(_ press: TerminalUI.KeyPress) -> TUIKeyOutcome {
        if press.key == .escape || (press.key == .character("]") && press.modifiers.contains(.control)) {
            cancelPrompt()
            status = "left pixel insert mode"
            return .handled()
        }
        if let spec = Self.keySpec(for: press) {
            return .handled(admit(.press(key: spec, ref: nil)))
        }
        if case .character(let character) = press.key, press.modifiers.subtracting(.shift).isEmpty {
            return .handled(admit(.insertText(Redacted(String(character)))))
        }
        return .handled()
    }

    /// True while every key the person types goes straight to the page from pixel insert mode.
    public var isTypingIntoPage: Bool { prompt == .pixelInsert }

    /// The daemon has carried out one action of the person. Its redacted `summary` becomes the status
    /// line, except for a key typed into the page from pixel insert mode: such a key never reaches the
    /// status line. Its answer can also come back after Esc has already said "left pixel insert mode",
    /// and must not overwrite that.
    public mutating func finishHumanInput(summary: String, typedIntoPage: Bool) {
        isBusy = false
        if !typedIntoPage { status = TUIText.sanitized(summary) }
    }

    /// The `press` key spec of a terminal key, such as `Enter`, `Shift+Tab`, `Control+a` or `é`. Nil for
    /// a character that is more than one Unicode scalar, which goes to the page as text instead.
    public static func keySpec(for press: TerminalUI.KeyPress) -> String? {
        var modifiers: [String] = []
        if press.modifiers.contains(.control) { modifiers.append("Control") }
        if press.modifiers.contains(.option) { modifiers.append("Alt") }
        if press.modifiers.contains(.command) { modifiers.append("Meta") }
        let key: String
        switch press.key {
        case .character(let character):
            guard character.unicodeScalars.count == 1 else { return nil }
            key = String(character)
        case .backtab:
            modifiers.append("Shift")
            key = "Tab"
        case .function(let number):
            key = "F\(number)"
        default:
            guard let name = namedKeys[press.key] else { return nil }
            if press.modifiers.contains(.shift) { modifiers.append("Shift") }
            key = name
        }
        let spec = (modifiers + [key]).joined(separator: "+")
        return (try? ABCore.KeyPress(parsing: spec)) == nil ? nil : spec
    }

    // MARK: - Mouse

    /// What a mouse event over the picture asks of the page. The left button goes to the page as the
    /// hand works it: the press where it goes down, a move for every cell the pointer crosses while it
    /// is held, and the release where it comes up. A press and a release at one point are a click;
    /// whatever lies between them is the person's own drag, at the person's own pace.
    public mutating func handlePixelMouse(_ event: MouseEvent, imageRect: TerminalRect) -> [BrowserTUIIntent] {
        guard let frame = pixel else { return [] }
        switch (event.kind, event.button) {
        case (.down, .left):
            return beginPress(at: event.location, imageRect: imageRect, frame: frame)
        case (.drag, .left), (.drag, nil):
            return movePress(to: event.location, imageRect: imageRect, frame: frame)
        case (.up, .left), (.up, nil):
            return endPress(at: event.location, imageRect: imageRect, frame: frame)
        case (.down, .right), (.down, .middle):
            let point = PixelGeometry.viewportPoint(cell: event.location, imageRect: imageRect, frame: frame)
            let button: ABCore.MouseButton = event.button == .right ? .right : .middle
            return point.map { admit(.pointerButtonClick(x: $0.x, y: $0.y, button: button)) } ?? []
        default:
            return PixelGeometry.intent(for: event, imageRect: imageRect, frame: frame).map { admit($0) } ?? []
        }
    }

    /// The left button goes down. A press outside the picture, or without the lease, starts nothing.
    private mutating func beginPress(
        at location: TerminalPoint, imageRect: TerminalRect, frame: PixelFrame
    ) -> [BrowserTUIIntent] {
        // A release the terminal never reported must not leave the button down under a new press.
        let stale = pixelDragPoint.map { admit(.pointerUp(x: $0.x, y: $0.y)) } ?? []
        pixelDragStart = nil
        pixelDragPoint = nil
        guard let point = PixelGeometry.viewportPoint(cell: location, imageRect: imageRect, frame: frame) else {
            return stale
        }
        let press = admit(.pointerDown(x: point.x, y: point.y))
        guard !press.isEmpty else { return stale }
        pixelDragStart = location
        pixelDragPoint = point
        return stale + press
    }

    /// The pointer moves with the button held. A move inside the cell the page already knows is not
    /// sent again; a pointer that leaves the picture stays at its edge.
    private mutating func movePress(
        to location: TerminalPoint, imageRect: TerminalRect, frame: PixelFrame
    ) -> [BrowserTUIIntent] {
        guard pixelDragStart != nil,
            let point = PixelGeometry.clampedViewportPoint(cell: location, imageRect: imageRect, frame: frame),
            point != pixelDragPoint
        else { return [] }
        pixelDragPoint = point
        return admit(.pointerDragMove(x: point.x, y: point.y))
    }

    /// The left button comes up. A terminal that reported no move on the way still gets the pointer to
    /// where the button is released before it is released there.
    private mutating func endPress(
        at location: TerminalPoint, imageRect: TerminalRect, frame: PixelFrame
    ) -> [BrowserTUIIntent] {
        guard pixelDragStart != nil else { return [] }
        let moved = movePress(to: location, imageRect: imageRect, frame: frame)
        let point = pixelDragPoint
        let click = location == pixelDragStart
        pixelDragStart = nil
        pixelDragPoint = nil
        return moved + (point.map { admit(.pointerUp(x: $0.x, y: $0.y, click: click)) } ?? [])
    }

    // MARK: - Graphics

    /// Draws frames with `next`. Half blocks need the pixels of the frame, so they are decoded here.
    public mutating func setGraphics(_ next: TerminalGraphicsProtocol) -> [BrowserTUIIntent] {
        status = next == .kitty ? "pixel view drawn with Kitty graphics" : "pixel view drawn with half blocks"
        guard next != graphics else { return [] }
        graphics = next
        if next == .halfBlock {
            pixel?.decodePixels()
        } else {
            pixel?.rgba = nil
        }
        return [.setGraphics(next)]
    }
}
