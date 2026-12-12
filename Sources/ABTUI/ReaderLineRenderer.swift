import Foundation
public import TerminalUI

/// One element mark on a reader line: `[e3]` after a link or before a field, or `· e6 ]` in a button.
struct ReaderMark: Sendable, Equatable {
    var ref: Int
    /// The mark itself.
    var mark: Range<String.Index>
    /// The digits after `e`, which a link hint replaces with its code.
    var number: Range<String.Index>
    /// The link or button the mark belongs to, mark included.
    var run: Range<String.Index>
    var isButton: Bool
}

/// Draws a reader line with styled segments: the focused element of a line with several, and the link
/// hint codes in place of the `[eN]` marks.
public enum ReaderLineRenderer {
    /// Characters that end the text before a link, such as the bars between navigation links.
    private static let separators: Set<Character> = ["|", "│", "·", "•", "–", "—", ",", ";", "(", ")"]
    /// Columns a line may grow by when hint codes take the place of marks.
    static let hintGrowthLimit = 2

    // MARK: - Marks

    /// The element marks of `text`, in order.
    static func marks(in text: String) -> [ReaderMark] {
        var marks: [ReaderMark] = []
        var index = text.startIndex
        var runStart = text.startIndex
        while index < text.endIndex {
            guard var found = mark(in: text, at: index) else {
                index = text.index(after: index)
                continue
            }
            let lower = found.isButton
                ? buttonStart(in: text, from: runStart, to: index) : linkStart(in: text, from: runStart, to: index)
            found.run = lower..<found.mark.upperBound
            marks.append(found)
            index = found.mark.upperBound
            runStart = index
        }
        return marks
    }

    /// The `[e<digits>]` or `· e<digits> ]` mark that starts at `start`, with its run not yet known.
    private static func mark(in text: String, at start: String.Index) -> ReaderMark? {
        let tail = text[start...]
        let isButton = tail.hasPrefix("· e")
        guard isButton || tail.hasPrefix("[e") else { return nil }
        let digitStart = text.index(start, offsetBy: isButton ? 3 : 2)
        let digits = text[digitStart...].prefix { $0.isASCII && $0.isNumber }
        let close = isButton ? " ]" : "]"
        guard !digits.isEmpty, let ref = Int(digits), text[digits.endIndex...].hasPrefix(close) else { return nil }
        let end = text.index(digits.endIndex, offsetBy: close.count)
        return ReaderMark(
            ref: ref, mark: start..<end, number: digitStart..<digits.endIndex, run: start..<end, isButton: isButton)
    }

    /// Where the title of a link before the mark at `end` starts: after the last separator since `start`.
    private static func linkStart(in text: String, from start: String.Index, to end: String.Index) -> String.Index {
        var lower = text[start..<end].lastIndex { separators.contains($0) }.map { text.index(after: $0) } ?? start
        while lower < end, text[lower].isWhitespace { lower = text.index(after: lower) }
        return lower
    }

    /// The `[ ` that opens the button whose mark starts at `end`.
    private static func buttonStart(in text: String, from start: String.Index, to end: String.Index) -> String.Index {
        text[start..<end].range(of: "[ ", options: .backwards)?.lowerBound ?? start
    }

    // MARK: - Drawing

    /// The line as text. On a line with two or more elements only the run of `focused` is highlighted
    /// in the accent; the marks of the other elements are muted so the prose stays in front. While hints
    /// are shown, each mark with a hint shows its code instead of its number.
    public static func text(_ line: String, refs: [Int], focused: Int?, hints: [TUIHint]) -> Text {
        let marks = marks(in: line)
        if !hints.isEmpty {
            return hinted(line, marks: marks, hints: hints)
        }
        let highlighted = refs.count >= 2 ? focused : nil
        var parts = TextParts()
        var cursor = line.startIndex
        for mark in marks where mark.ref != focused || highlighted != nil {
            let isActive = mark.ref == highlighted
            let range = isActive ? mark.run : mark.mark
            guard range.lowerBound >= cursor else { continue }
            parts.append(Text(String(line[cursor..<range.lowerBound])), isEmpty: cursor == range.lowerBound)
            let piece = Text(String(line[range]))
            parts.append(
                isActive
                    ? piece.foregroundStyle(TUITheme.accent).bold().underline()
                    : piece.foregroundStyle(TUITheme.textSecondary))
            cursor = range.upperBound
        }
        parts.append(Text(String(line[cursor...])), isEmpty: cursor == line.endIndex && !marks.isEmpty)
        return parts.text
    }

    /// The line with hint codes in place of the numbers of its marks. A code longer than the number it
    /// replaces widens the line; past `hintGrowthLimit` columns the brackets give way to the code alone.
    private static func hinted(_ line: String, marks: [ReaderMark], hints: [TUIHint]) -> Text {
        let codes = Dictionary(hints.map { ($0.ref, $0.code) }) { first, _ in first }
        let growth = marks.reduce(0) { total, mark in
            total + max(0, (codes[mark.ref]?.count ?? 0) - line[mark.number].count - 1)
        }
        let isCompact = growth > hintGrowthLimit
        var parts = TextParts()
        var cursor = line.startIndex
        for mark in marks {
            guard let code = codes[mark.ref] else { continue }
            let replaced = replacedRange(of: mark, in: line, isCompact: isCompact)
            parts.append(Text(String(line[cursor..<replaced.lowerBound])), isEmpty: cursor == replaced.lowerBound)
            let label = mark.isButton || isCompact ? code : "[\(code)]"
            parts.append(Text(label).foregroundStyle(TUITheme.accent).bold())
            cursor = replaced.upperBound
        }
        parts.append(Text(String(line[cursor...])), isEmpty: cursor == line.endIndex)
        return parts.text
    }

    /// What a code replaces: the whole `[eN]` of a link, or the `eN` of a button, with its `· ` when compact.
    private static func replacedRange(
        of mark: ReaderMark, in line: String, isCompact: Bool
    ) -> Range<String.Index> {
        guard mark.isButton else { return mark.mark }
        let lower = isCompact ? mark.mark.lowerBound : line.index(before: mark.number.lowerBound)
        return lower..<mark.number.upperBound
    }
}

/// Styled texts joined in order.
private struct TextParts {
    private var joined: Text?

    var text: Text { joined ?? Text("") }

    mutating func append(_ part: Text, isEmpty: Bool = false) {
        guard !isEmpty else { return }
        joined = joined.map { $0 + part } ?? part
    }
}
