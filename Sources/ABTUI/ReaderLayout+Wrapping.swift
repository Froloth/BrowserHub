import TerminalUI

/// A piece of text and the terminal columns it takes.
struct ReaderRun: Equatable {
    var text = ""
    var width = 0

    init(_ text: String = "") {
        self.text = text
        self.width = GraphemeWidth.width(of: text)
    }

    mutating func append(_ other: Self) {
        text += other.text
        width += other.width
    }
}

extension ReaderLayout {
    /// Greedy word wrap by display width. A word wider than a line is cut into pieces at grapheme
    /// boundaries, and a `[eN]` element mark is never cut.
    static func wrap(_ text: String, width: Int) -> [String] {
        var lines: [String] = []
        var line = ReaderRun()
        for word in text.split(separator: " ").flatMap({ pieces(of: String($0), width: width) }) {
            if line.text.isEmpty {
                line = word
            } else if line.width + 1 + word.width <= width {
                line.append(ReaderRun(" "))
                line.append(word)
            } else {
                lines.append(line.text)
                line = word
            }
        }
        if !line.text.isEmpty || lines.isEmpty { lines.append(line.text) }
        return lines
    }

    private static func pieces(of word: String, width: Int) -> [ReaderRun] {
        let whole = ReaderRun(word)
        guard whole.width > width else { return [whole] }
        var pieces: [ReaderRun] = []
        var piece = ReaderRun()
        for atom in atoms(of: word, limit: width) {
            if piece.width + atom.width > width, !piece.text.isEmpty {
                pieces.append(piece)
                piece = ReaderRun()
            }
            piece.append(atom)
        }
        if !piece.text.isEmpty { pieces.append(piece) }
        return pieces
    }

    /// The units a word breaks into: an `[eN]` mark that fits in `limit` columns, or one grapheme.
    private static func atoms(of word: String, limit: Int) -> [ReaderRun] {
        var atoms: [ReaderRun] = []
        var index = word.startIndex
        while index < word.endIndex {
            var end = word.index(after: index)
            if word[index] == "[", let close = elementMarkEnd(in: word, from: index),
               word.distance(from: index, to: close) <= limit {
                end = close
            }
            atoms.append(ReaderRun(String(word[index..<end])))
            index = end
        }
        return atoms
    }

    /// The index after the `]` of an `[e<digits>]` mark that starts at `start`, or nil.
    private static func elementMarkEnd(in word: String, from start: String.Index) -> String.Index? {
        let tail = word[start...]
        guard tail.hasPrefix("[e") else { return nil }
        let digits = tail.dropFirst(2).prefix { $0.isASCII && $0.isNumber }
        let close = digits.endIndex
        guard !digits.isEmpty, close < word.endIndex, word[close] == "]" else { return nil }
        return word.index(after: close)
    }
}
