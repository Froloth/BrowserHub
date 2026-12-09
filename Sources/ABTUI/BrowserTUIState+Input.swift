import ABCore
public import TerminalUI

/// What a key press did: whether the scene took it, and what it asks of the daemon.
public struct TUIKeyOutcome: Sendable, Equatable {
    public var result: TerminalUI.KeyPress.Result
    public var intents: [BrowserTUIIntent]

    public static let ignored = Self(result: .ignored, intents: [])

    public static func handled(_ intents: [BrowserTUIIntent] = []) -> Self {
        Self(result: .handled, intents: intents)
    }
}

/// What a key does while no field has focus.
private enum KeyCommand: Sendable {
    /// Open the command line with this text already in it.
    case openCommand(String)
    case intent(BrowserTUIIntent)
    /// Move focus this many rows, or scroll the pixel view by as many lines.
    case step(Int)
    case local(TUILocalCommand)
    /// Show the overlay that lists every key and command.
    case help
}

/// What a key changes in the scene itself: the view, the logs, search, hints and pixel insert.
enum TUILocalCommand: Sendable {
    case toggleReader
    case togglePixel
    case toggleLogs
    case search
    case nextMatch
    case previousMatch
    case hints
    case pixelInsert
}

/// Keyboard and prompt handling as pure state changes. Every function returns the intents it leaves
/// for the daemon side; the state itself is changed in place.
extension BrowserTUIState {
    public static let takeoverHint = "take over first: press t"
    /// CSS pixels one line step scrolls the pixel view.
    public static let scrollLine = 40.0
    static let farStep = 1_000_000

    private static let characterCommands: [Character: KeyCommand] = [
        ":": .openCommand(""), "o": .openCommand("open "),
        "q": .intent(.quit), "t": .intent(.takeover), "h": .intent(.handback), "r": .intent(.refresh),
        "R": .intent(.reload), "[": .intent(.back), "]": .intent(.forward),
        "j": .step(1), "k": .step(-1), "g": .step(-farStep), "G": .step(farStep),
        "v": .local(.toggleReader), "p": .local(.togglePixel), "l": .local(.toggleLogs), "/": .local(.search),
        "n": .local(.nextMatch), "N": .local(.previousMatch), "f": .local(.hints), "i": .local(.pixelInsert),
        "?": .help
    ]

    private static let keySteps: [KeyEquivalent: Int] = [
        .upArrow: -1, .downArrow: 1, .pageUp: -10, .pageDown: 10, .home: -farStep, .end: farStep
    ]

    /// A key that reached the scene: every key while the prompt is closed, and the keys a focused field
    /// did not take while it is open. `Ctrl+L` repaints the terminal unless every key goes to the page,
    /// and the help overlay takes every other key while it is shown.
    public mutating func handle(_ press: TerminalUI.KeyPress) -> TUIKeyOutcome {
        if prompt != .pixelInsert, Self.isRedrawKey(press) { return .handled([.redraw]) }
        if isShowingHelp { return handleHelpKey(press) }
        return switch prompt {
        case .idle: handleIdleKey(press)
        case .pixelInsert: handlePixelInsertKey(press)
        case .hint: handleHintKey(press)
        case .select: handleSelectKey(press)
        case .command, .editor, .search: handlePromptKey(press)
        }
    }

    private mutating func handleIdleKey(_ press: TerminalUI.KeyPress) -> TUIKeyOutcome {
        if mode == .reader, let motion = Self.readerMotion(for: press) { return run(motion) }
        guard press.modifiers.subtracting(.shift).isEmpty else { return .ignored }
        if mode == .reader, press.key == .character("I") { return .handled(toggleImageMode()) }
        if let step = Self.keySteps[press.key] { return .handled(self.step(step)) }
        switch press.key {
        case .return, .space:
            return .handled(activateFocusedRow())
        case .escape:
            status = ""
            return .handled()
        case .character(let character):
            return handle(character)
        default:
            return .ignored
        }
    }

    /// A key that the open prompt's field did not take. That happens for Escape and the arrows, and for
    /// keys that arrive before the field has the keyboard. Those belong to the prompt as well: a
    /// character typed for a field must never run as a command of the scene.
    private mutating func handlePromptKey(_ press: TerminalUI.KeyPress) -> TUIKeyOutcome {
        if multilineEditor != nil, let outcome = handleMultilineKey(press) { return outcome }
        switch press.key {
        case .escape:
            cancelPrompt()
        case .return:
            // Control-Return asks the input to submit its form as well; the field leaves it to the scene.
            return .handled(submitPrompt(submitting: press.modifiers.contains(.control)))
        case .delete:
            if !promptText.isEmpty { promptText.removeLast() }
            promptEdits += 1
        case .space:
            promptText.append(" ")
            promptEdits += 1
        case .character(let character) where press.modifiers.subtracting(.shift).isEmpty:
            promptText.append(character)
            promptEdits += 1
        default:
            break
        }
        return .handled()
    }

    private mutating func handle(_ character: Character) -> TUIKeyOutcome {
        if let digit = character.wholeNumberValue, (1...9).contains(digit), character.isASCII {
            guard let tab = try? TabID(number: digit), tabs.contains(where: { $0.id == tab }) else {
                status = "no tab t\(digit)"
                return .handled()
            }
            return .handled(admit(.switchTab(tab)))
        }
        switch Self.characterCommands[character] {
        case .openCommand(let text):
            prompt = .command
            promptText = text
            return .handled()
        case .intent(let intent):
            return .handled(admit(intent))
        case .step(let count):
            return .handled(step(count))
        case .local(let command):
            return run(command)
        case .help:
            openHelp()
            return .handled()
        case nil:
            return .ignored
        }
    }

    /// Applies what an intent changes at once and returns it for the daemon side, or keeps it back
    /// with a hint when it needs the control lease and this TUI does not hold it.
    public mutating func admit(_ intent: BrowserTUIIntent) -> [BrowserTUIIntent] {
        guard !intent.needsLease || lease.isHeldHere else {
            status = Self.takeoverHint
            return []
        }
        if case .setMode(let next) = intent {
            guard next != mode else { return [] }
            switchMode(to: next)
        }
        return [intent]
    }

    /// In the tree, moves focus by `count` rows. In the pixel view, scrolls the page by as many lines
    /// at the middle of the viewport.
    private mutating func step(_ count: Int) -> [BrowserTUIIntent] {
        guard mode == .pixel else {
            focusedRowID = SemanticTree.focusID(from: focusedRowID, offset: count, in: rows)
            return []
        }
        guard let pixel else { return [] }
        let lines = Double(min(max(count, -25), 25))
        return admit(
            .pointerScroll(
                x: pixel.viewportWidth / 2, y: pixel.viewportHeight / 2, deltaY: lines * Self.scrollLine))
    }

    /// Return on the focused row: a click, or the input for a field.
    public mutating func activateFocusedRow() -> [BrowserTUIIntent] {
        guard mode != .pixel else { return [] }
        guard let row = focusedRow, let number = row.elementNumber else {
            status = rows.isEmpty ? "nothing to act on yet" : "move to an element with ↑ and ↓ first"
            return []
        }
        guard lease.isHeldHere else {
            status = Self.takeoverHint
            return []
        }
        switch row.activation {
        case .inert:
            return []
        case .click:
            return [.click(ref: number)]
        case .select(let options):
            openSelect(ref: number, label: row.name, options: options)
            return []
        case let .edit(secure, multiline):
            let label = "\(row.role) \"\(row.name)\""
            let editor = TUIEditor(
                ref: number, label: label, kind: .fill, isSecure: secure, role: row.role, isMultiline: multiline)
            if multiline, !secure {
                openTextarea(editor, text: row.value ?? "")
            } else {
                open(editor)
            }
            return []
        }
    }

    /// Focuses a row, as a click on it does, and activates it.
    public mutating func activate(rowID: String) -> [BrowserTUIIntent] {
        guard rows.contains(where: { $0.id == rowID && $0.elementNumber != nil }) else { return [] }
        focusedRowID = rowID
        return activateFocusedRow()
    }

    private mutating func open(_ editor: TUIEditor) {
        prompt = .editor(editor)
        promptText = ""
        status = ""
    }

    /// A click on the address: the command line with `open ` in it, as `o` opens it. An open prompt closes
    /// first and forgets its text; nothing goes to the page before Return.
    public mutating func openAddressBar() {
        if prompt != .idle { cancelPrompt() }
        isShowingHelp = false
        prompt = .command
        promptText = "open "
        promptEdits += 1
    }

    /// Closes the prompt and forgets what was typed into it.
    public mutating func cancelPrompt() {
        prompt = .idle
        promptText = ""
        hints = []
    }

    /// Return in the prompt: runs the command line, or sends the text of the input to its element.
    /// The text leaves the state here, inside `Redacted`. With `submitting`, or in a search box, an Enter
    /// press follows the text so the form is submitted; a protected field never submits this way.
    public mutating func submitPrompt(submitting: Bool = false) -> [BrowserTUIIntent] {
        let text = promptText
        let submitted = prompt
        cancelPrompt()
        switch submitted {
        case .idle, .hint, .pixelInsert, .select:
            return []
        case .command:
            return run(commandLine: text)
        case .search:
            return search(text)
        case .editor(let editor):
            guard lease.isHeldHere else {
                status = Self.takeoverHint
                return []
            }
            return send(Redacted(text), to: editor, submitting: submitting)
        }
    }

    private mutating func send(
        _ text: Redacted<String>, to editor: TUIEditor, submitting: Bool
    ) -> [BrowserTUIIntent] {
        let write: BrowserTUIIntent =
            editor.kind == .fill ? .fill(ref: editor.ref, text: text) : .type(ref: editor.ref, text: text)
        guard !editor.isSecure, submitting || editor.submitsOnReturn else {
            status = "sending input to @e\(editor.ref) [redacted]"
            return [write]
        }
        status = "submitting input to @e\(editor.ref) [redacted]"
        return [write, .press(key: "Enter", ref: nil)]
    }

    private mutating func run(commandLine: String) -> [BrowserTUIIntent] {
        let outcome = TUICommandLine.parse(commandLine, rows: rows, searchTemplate: searchTemplate)
        switch outcome {
        case .intent(let intent):
            status = ""
            return admit(intent)
        case .edit(let editor):
            openFromCommandLine(editor)
            return []
        case .failure(let message):
            status = message
            return []
        case .find(let query):
            return search(query)
        case .focus, .toggleLogs, .graphics, .help, .images:
            return runScene(commandLine: outcome)
        }
    }

    /// The commands of the line that change only the scene: focus mode, the logs, the image protocol,
    /// help and inline images.
    private mutating func runScene(commandLine outcome: TUICommandOutcome) -> [BrowserTUIIntent] {
        switch outcome {
        case .focus(let isOn):
            setFocusMode(isOn ?? !focusMode)
            return []
        case .toggleLogs:
            return run(.toggleLogs).intents
        case let .graphics(protocolName, force):
            return requestGraphics(protocolName, force: force)
        case .help:
            openHelp()
            return []
        case .images(let next):
            return next.map { setImageMode($0) } ?? toggleImageMode()
        case .intent, .edit, .failure, .find:
            return []
        }
    }

    /// `:fill @eN` or `:type @eN`: the input of the element, as the drawer for a textarea.
    private mutating func openFromCommandLine(_ command: TUIEditor) {
        guard lease.isHeldHere else {
            status = Self.takeoverHint
            return
        }
        var editor = command
        let row = rows.first { $0.elementNumber == editor.ref }
        if editor.role.isEmpty { editor.role = row?.role ?? "" }
        editor.isMultiline = !editor.isSecure && (row?.isMultiline ?? false)
        if editor.isMultiline {
            openTextarea(editor, text: editor.kind == .fill ? row?.value ?? "" : "")
        } else {
            open(editor)
        }
    }
}
