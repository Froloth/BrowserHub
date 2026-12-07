/// One wrapped line and the columns it occupies.
public struct ShapedLine: Sendable, Equatable {
    public var text: String
    public var cols: Int

    public init(text: String, cols: Int) {
        self.text = text
        self.cols = cols
    }
}

/// Text wrapped for a given width.
public struct ShapedText: Sendable, Equatable {
    public var lines: [ShapedLine]
    /// Columns of the widest line.
    public var usedCols: Int
    /// The width the text was wrapped at. `TextShaper.unbounded` when no line had to be broken, because
    /// such a result is valid at every width from `usedCols` up.
    public var maxWidth: Int
    /// True when a line limit cut the text and the last line ends with `…`.
    public var isTruncated: Bool

    /// Narrowest width at which wrapping gives exactly these lines.
    ///
    /// A greedy wrap at `maxWidth` puts as many words on a line as fit. At any width from `usedCols` to
    /// `maxWidth` the same words still fit and the next word still does not, so the lines are the same.
    /// A truncated result is only reused at its own width.
    public var reusableFrom: Int { isTruncated ? maxWidth : usedCols }
}

/// What a text node asks the shaper for.
public struct TextShapeRequest: Sendable, Hashable {
    public var text: String
    public var maxWidth: Int
    /// Zero means no limit.
    public var lineLimit: Int

    public init(text: String, maxWidth: Int = TextShaper.unbounded, lineLimit: Int = 0) {
        self.text = text
        self.maxWidth = maxWidth
        self.lineLimit = lineLimit
    }
}

/// Wraps text into lines of terminal cells. Pure: the same request always gives the same result.
public enum TextShaper {
    public static let unbounded = Int.max

    /// Breaks `request.text` at spaces where it can and inside a word where it must. Wide graphemes
    /// (Hangul, CJK, emoji) may break between any two of them. Control characters are dropped, so text
    /// from a web page cannot carry escape sequences into a frame.
    public static func shape(_ request: TextShapeRequest) -> ShapedText {
        var breaker = LineBreaker(
            maxWidth: max(1, request.maxWidth),
            lineLimit: request.lineLimit > 0 ? request.lineLimit : Int.max
        )
        breaker.consume(request.text)
        return breaker.result()
    }

    public static func shape(_ text: String, maxWidth: Int = unbounded, lineLimit: Int = 0) -> ShapedText {
        shape(TextShapeRequest(text: text, maxWidth: maxWidth, lineLimit: lineLimit))
    }
}

private struct LineBreaker {
    let maxWidth: Int
    let lineLimit: Int

    private var lines: [ShapedLine] = []
    private var line = ""
    private var cols = 0
    /// A run of narrow graphemes that is kept together when it fits on a line.
    private var word = ""
    private var wordCols = 0
    /// Spaces seen since the last word. They are written only when another word follows on the same line.
    private var spaces = 0
    private var didWrap = false
    private var overflowed = false

    init(maxWidth: Int, lineLimit: Int) {
        self.maxWidth = maxWidth
        self.lineLimit = lineLimit
    }

    mutating func consume(_ text: String) {
        for grapheme in text {
            if lines.count >= lineLimit {
                overflowed = true
                return
            }
            if grapheme.isNewline {
                endParagraph()
            } else {
                add(grapheme == "\t" ? " " : grapheme)
            }
        }
        endParagraph()
    }

    func result() -> ShapedText {
        var kept = lines
        var truncated = overflowed
        if kept.count > lineLimit {
            kept.removeLast(kept.count - lineLimit)
            truncated = true
        }
        if truncated, let last = kept.popLast() {
            kept.append(Self.withEllipsis(last, maxWidth: maxWidth))
        }
        let used = kept.reduce(0) { max($0, $1.cols) }
        let width = didWrap || truncated ? maxWidth : TextShaper.unbounded
        return ShapedText(lines: kept, usedCols: used, maxWidth: width, isTruncated: truncated)
    }

    private mutating func add(_ grapheme: Character) {
        let width = GraphemeWidth.width(of: grapheme)
        if width == 0 { return }
        if grapheme == " " {
            flushWord()
            spaces += 1
        } else if width == 2 {
            flushWord()
            place(String(grapheme), cols: 2)
        } else {
            word.append(grapheme)
            wordCols += width
        }
    }

    private mutating func flushWord() {
        guard wordCols > 0 else { return }
        let pending = word
        let pendingCols = wordCols
        word = ""
        wordCols = 0
        place(pending, cols: pendingCols)
    }

    private mutating func place(_ token: String, cols tokenCols: Int) {
        if cols + spaces + tokenCols <= maxWidth {
            line += String(repeating: " ", count: spaces) + token
            cols += spaces + tokenCols
            spaces = 0
            return
        }
        if lines.count == lineLimit - 1 {
            fillLastLine(token)
            return
        }
        if cols > 0 { wrapLine() }
        spaces = 0
        if tokenCols <= maxWidth || tokenCols <= 2 {
            line = token
            cols = tokenCols
            return
        }
        // A word longer than a whole line is cut wherever the line ends.
        for grapheme in token {
            if cols + 1 > maxWidth { wrapLine() }
            line.append(grapheme)
            cols += 1
        }
    }

    /// The last line a limit allows takes as much of `token` as fits, so the cut falls at the line end
    /// and not at the last space.
    private mutating func fillLastLine(_ token: String) {
        var pending = String(repeating: " ", count: spaces) + token
        spaces = 0
        while let grapheme = pending.first {
            let width = GraphemeWidth.width(of: grapheme)
            if cols + width > maxWidth { break }
            line.append(pending.removeFirst())
            cols += width
        }
        wrapLine()
        overflowed = true
    }

    private mutating func wrapLine() {
        lines.append(ShapedLine(text: line, cols: cols))
        line = ""
        cols = 0
        didWrap = true
    }

    private mutating func endParagraph() {
        flushWord()
        if cols + spaces <= maxWidth {
            line += String(repeating: " ", count: spaces)
            cols += spaces
        }
        spaces = 0
        lines.append(ShapedLine(text: line, cols: cols))
        line = ""
        cols = 0
    }

    private static func withEllipsis(_ line: ShapedLine, maxWidth: Int) -> ShapedLine {
        var text = line.text
        var used = line.cols
        while used + 1 > maxWidth, let last = text.popLast() {
            used -= GraphemeWidth.width(of: last)
        }
        return ShapedLine(text: text + "…", cols: used + 1)
    }
}
