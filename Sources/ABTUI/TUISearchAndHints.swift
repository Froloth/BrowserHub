import ABCore
import Foundation
import TerminalUI

/// The views, `/` find in page, `n`/`N`, `f` link hints and the log column, as pure state changes.
extension BrowserTUIState {
    /// The keys of a link hint, home row first.
    public static let hintAlphabet: [Character] = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
    static let queryLimit = 32

    /// Runs a key that changes the scene itself.
    mutating func run(_ command: TUILocalCommand) -> TUIKeyOutcome {
        switch command {
        case .toggleReader:
            return .handled(admit(.setMode(mode == .reader ? .semantic : .reader)))
        case .togglePixel:
            return .handled(admit(.setMode(mode == .pixel ? lastTextMode : .pixel)))
        case .toggleLogs:
            guard mode != .pixel else { return .ignored }
            showsLogs.toggle()
            status = showsLogs ? "logs shown · l hides them" : "logs hidden · l shows them"
            return .handled()
        case .search:
            return .handled(openTextModePrompt(.search))
        case .nextMatch, .previousMatch:
            return .handled(stepMatch(command == .nextMatch ? 1 : -1))
        case .hints:
            return .handled(startHints())
        case .pixelInsert:
            return mode == .pixel ? .handled(enterPixelInsert()) : .ignored
        }
    }

    /// Moves to another view. Search matches and hints belong to the rows of the view they were made in.
    /// The status of the text view goes too when the pixel view opens, so its key hints show.
    mutating func switchMode(to next: BrowserTUIMode) {
        if mode != .pixel { lastTextMode = mode }
        mode = next
        if next == .pixel { status = "" }
        if next != .pixel { pixel = nil }
        switch prompt {
        case .search, .hint, .pixelInsert, .select: cancelPrompt()
        case .idle, .command, .editor: break
        }
        searchMatches = []
        searchCursor = nil
    }

    private mutating func openTextModePrompt(_ next: TUIPrompt) -> [BrowserTUIIntent] {
        guard mode != .pixel else {
            status = "press p or v for a text view first"
            return []
        }
        prompt = next
        promptText = ""
        promptEdits += 1
        return []
    }

    // MARK: - Search

    /// Finds `text` in the rows of the view, case-insensitively, and jumps to the first match. An empty
    /// text searches for the last query again.
    public mutating func search(_ text: String) -> [BrowserTUIIntent] {
        let typed = text.trimmingCharacters(in: .whitespaces)
        let query = typed.isEmpty ? searchQuery : typed
        guard !query.isEmpty else { return [] }
        guard mode != .pixel else {
            status = "press p or v for a text view first"
            return []
        }
        searchQuery = query
        searchMatches = matchIDs(for: query)
        searchCursor = nil
        guard !searchMatches.isEmpty else {
            status = "no matches for \"\(TUIText.clipped(query, to: Self.queryLimit))\""
            return []
        }
        jumpToMatch(at: 0)
        return []
    }

    /// `n` and `N`: the next or previous match, around the ends.
    mutating func stepMatch(_ offset: Int) -> [BrowserTUIIntent] {
        guard !searchMatches.isEmpty else {
            guard !searchQuery.isEmpty else {
                status = "press / to find text on the page"
                return []
            }
            return search(searchQuery)
        }
        let count = searchMatches.count
        let current = searchCursor.flatMap { searchMatches.firstIndex(of: $0) } ?? (offset > 0 ? -1 : 0)
        jumpToMatch(at: ((current + offset) % count + count) % count)
        return []
    }

    /// After a new snapshot: the matches of the query on the new rows, the cursor kept when it still is one.
    mutating func refreshSearchMatches() {
        guard !searchQuery.isEmpty, mode != .pixel else { return }
        searchMatches = matchIDs(for: searchQuery)
        if let cursor = searchCursor, !searchMatches.contains(cursor) { searchCursor = nil }
    }

    private func matchIDs(for query: String) -> [String] {
        let needle = query.lowercased()
        if mode == .reader {
            return reader.blocks.filter { $0.text.lowercased().contains(needle) }.map(\.id)
        }
        return rows.filter { $0.label.lowercased().contains(needle) }.map(\.id)
    }

    private mutating func jumpToMatch(at index: Int) {
        let id = searchMatches[index]
        searchCursor = id
        let number = elementNumber(ofMatch: id)
        if let number { focusedRowID = "@e\(number)" }
        if mode == .reader {
            revealReaderLine { row in number.map { row.refs.contains($0) } ?? (row.blockID == id) }
        }
        let query = TUIText.clipped(searchQuery, to: Self.queryLimit)
        status = "match \(index + 1)/\(searchMatches.count) for \"\(query)\" · n next, N prev"
    }

    private func elementNumber(ofMatch id: String) -> Int? {
        if mode == .reader {
            guard let block = reader.blocks.first(where: { $0.id == id }) else { return nil }
            return Self.elementNumber(in: block.text, matching: searchQuery) ?? block.refs.first
        }
        return rows.first { $0.id == id }?.elementNumber
    }

    /// The element of the first `[eN]` mark, or button mark, that ends after the first case-insensitive
    /// match of `query` in `text`: the link the matched words belong to. Nil when no mark follows.
    static func elementNumber(in text: String, matching query: String) -> Int? {
        guard let match = text.range(of: query, options: .caseInsensitive) else { return nil }
        return ReaderLineRenderer.marks(in: text).first { $0.mark.upperBound > match.lowerBound }?.ref
    }

    // MARK: - Link hints

    /// Codes of one length for `count` elements, so no code is the start of another: one letter for up
    /// to nine elements, two for up to 81, and so on.
    public static func hintCodes(count: Int) -> [String] {
        guard count > 0 else { return [] }
        let base = hintAlphabet.count
        var length = 1
        var capacity = base
        while capacity < count {
            length += 1
            capacity *= base
        }
        return (0..<count).map { index in
            var digits: [Character] = []
            var rest = index
            for _ in 0..<length {
                digits.insert(hintAlphabet[rest % base], at: 0)
                rest /= base
            }
            return String(digits)
        }
    }

    /// `f`: a code for every element focus can land on.
    mutating func startHints() -> [BrowserTUIIntent] {
        guard mode != .pixel else {
            status = "press p or v for a text view first"
            return []
        }
        let refs = SemanticTree.focusable(rows).compactMap(\.elementNumber)
        guard !refs.isEmpty else {
            status = "no interactive elements on this page"
            return []
        }
        _ = openTextModePrompt(.hint)
        hints = zip(Self.hintCodes(count: refs.count), refs).map { TUIHint(code: $0, ref: $1) }
        status = ""
        return []
    }

    /// A key while hints are shown: a letter narrows them, Escape closes them.
    mutating func handleHintKey(_ press: TerminalUI.KeyPress) -> TUIKeyOutcome {
        switch press.key {
        case .escape:
            cancelPrompt()
            status = ""
        case .character(let character) where press.modifiers.subtracting(.shift).isEmpty:
            return .handled(narrowHints(with: character))
        default:
            break
        }
        return .handled()
    }

    private mutating func narrowHints(with character: Character) -> [BrowserTUIIntent] {
        let typed = promptText + String(character).lowercased()
        let matching = hints.filter { $0.code.hasPrefix(typed) }
        guard let first = matching.first else {
            cancelPrompt()
            status = "no hint \"\(TUIText.clipped(typed, to: 8))\""
            return []
        }
        guard matching.count > 1 else {
            cancelPrompt()
            focusedRowID = "@e\(first.ref)"
            return activateFocusedRow()
        }
        hints = matching
        promptText = typed
        return []
    }
}
