import ABCore
import Foundation
import TerminalUI

/// One line of an open select popover.
public struct TUISelectPopoverLine: Sendable, Equatable, Identifiable {
    public var id: String
    public var text: String
    public var isCursor: Bool
}

/// The inline select popover and the textarea drawer: forms edited in place, without a modal.
extension BrowserTUIState {
    /// Lines of text the textarea drawer shows below its header.
    public static let drawerTextLines = 3

    /// The option lines of `select`: at most `TUISelectPrompt.visibleOptions`, kept around the cursor.
    /// Each starts with the gutter, then `●` for the option the page has chosen and `○` for the others.
    public static func popoverLines(for select: TUISelectPrompt) -> [TUISelectPopoverLine] {
        let count = select.options.count
        let shown = min(count, TUISelectPrompt.visibleOptions)
        let start = min(max(0, select.cursor - shown / 2), count - shown)
        return (start..<(start + shown)).map { index in
            let option = select.options[index]
            let mark = option.isSelected ? "●" : "○"
            return TUISelectPopoverLine(
                id: "select-\(select.ref)-\(index)", text: TUITheme.gutter + "\(mark) \(option.label)",
                isCursor: index == select.cursor)
        }
    }

    /// The four lines of the textarea drawer: a header, then the last lines of the text, the cursor `▏`
    /// after the last one. The header names the field, `[e6] Reply (textarea · 2 lines)`, or for a field
    /// without a name `[e6] textarea (2 lines)`.
    public static func drawerLines(for editor: TUIEditor, text: String) -> [String] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let count = lines.count == 1 ? "1 line" : "\(lines.count) lines"
        let title = drawerName(of: editor).map { "\(TUIText.clipped($0, to: 28)) (textarea · \(count))" }
            ?? "textarea (\(count))"
        let header = TUITheme.gutter + "[e\(editor.ref)] \(title) · ⏎ newline · Ctrl+⏎ / ^D submit · Esc cancel"
        var shown = Array(lines.suffix(drawerTextLines))
        shown[shown.count - 1] += "▏"
        shown += Array(repeating: "", count: drawerTextLines - shown.count)
        return [header] + shown.map { TUITheme.gutter + $0 }
    }

    /// The name of the field in an editor label such as `textbox "Reply"`. Nil when the field has none:
    /// `textbox ""`, a bare role, or an empty label.
    static func drawerName(of editor: TUIEditor) -> String? {
        var name = editor.label.trimmingCharacters(in: .whitespaces)
        let role = editor.role.isEmpty ? "textbox" : editor.role
        for prefix in [role + " ", "textbox "] where name.hasPrefix(prefix) {
            name = String(name.dropFirst(prefix.count))
            break
        }
        if name.count >= 2, name.hasPrefix("\""), name.hasSuffix("\"") { name = String(name.dropFirst().dropLast()) }
        let blank = name.trimmingCharacters(in: .whitespaces)
        return blank.isEmpty || [role, "textbox", "textarea", "element"].contains(blank) ? nil : blank
    }

    /// The textarea editor that is open, if one is.
    var multilineEditor: TUIEditor? {
        guard case .editor(let editor) = prompt, editor.isMultiline else { return nil }
        return editor
    }

    /// Opens the popover of a select beneath its element, with the cursor on the chosen option.
    mutating func openSelect(ref: Int, label: String, options: [TUISelectOption]) {
        let cursor = options.firstIndex(where: \.isSelected) ?? 0
        prompt = .select(TUISelectPrompt(ref: ref, label: label, options: options, cursor: cursor))
        promptText = ""
        status = ""
        if mode == .reader {
            let shown = min(options.count, TUISelectPrompt.visibleOptions)
            revealReaderLine(below: shown) { $0.refs.contains(ref) }
        }
    }

    /// Opens the textarea drawer with the text the field holds now.
    mutating func openTextarea(_ editor: TUIEditor, text: String) {
        prompt = .editor(editor)
        promptText = text
        promptEdits += 1
        status = ""
    }

    /// A key while a select popover is open: `j`/`k` and the arrows move, Return or Space chooses,
    /// Escape closes it with focus and scroll as they were. Every other key stays with the popover.
    mutating func handleSelectKey(_ press: TerminalUI.KeyPress) -> TUIKeyOutcome {
        guard case .select(var select) = prompt else { return .handled() }
        switch press.key {
        case .downArrow, .character("j"):
            select.cursor = min(select.cursor + 1, select.options.count - 1)
            prompt = .select(select)
        case .upArrow, .character("k"):
            select.cursor = max(select.cursor - 1, 0)
            prompt = .select(select)
        case .return, .space:
            return .handled(choose(in: select))
        case .escape:
            cancelPrompt()
            status = ""
        default:
            break
        }
        return .handled()
    }

    private mutating func choose(in select: TUISelectPrompt) -> [BrowserTUIIntent] {
        cancelPrompt()
        guard select.options.indices.contains(select.cursor) else { return [] }
        let label = select.options[select.cursor].label
        let intents = admit(.select(ref: select.ref, values: [label]))
        if !intents.isEmpty { status = "selecting \"\(TUIText.clipped(label, to: 32))\" in @e\(select.ref)" }
        return intents
    }

    /// Return in the textarea drawer adds a line; Control-Return sends the text with `fill` and no Enter.
    /// Control-D sends it too, for terminals such as Terminal.app that send Control-Return as Return.
    /// Nil for every other key, which the drawer handles as any prompt does.
    mutating func handleMultilineKey(_ press: TerminalUI.KeyPress) -> TUIKeyOutcome? {
        if press.key == .character("d"), press.modifiers.contains(.control) {
            return .handled(submitPrompt(submitting: false))
        }
        guard press.key == .return else { return nil }
        guard press.modifiers.contains(.control) else {
            promptText.append("\n")
            promptEdits += 1
            return .handled()
        }
        return .handled(submitPrompt(submitting: false))
    }
}
