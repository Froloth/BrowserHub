public import ABCore

/// One block of the reader view: a heading, a paragraph, a list item, a table row, a callout, an image or
/// a form control. The text is whole; it is wrapped to the pane when it is laid out.
public struct ReaderBlock: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case heading(level: Int)
        case prose
        case listItem(depth: Int)
        case tableRow
        case alert
        case image
        case control
    }

    public var id: String
    public var kind: Kind
    public var text: String
    /// The numbers of the `@eN` elements inside the block, in document order.
    public var refs: [Int]

    public init(id: String, kind: Kind, text: String, refs: [Int] = []) {
        self.id = id
        self.kind = kind
        self.text = text
        self.refs = refs
    }
}

/// How a line of the reader view is drawn.
public enum ReaderRowStyle: Sendable, Equatable {
    case heading
    case prose
    case control
    case alert
    case muted
}

/// One line of the reader view, wrapped to the reading measure.
public struct ReaderRow: Sendable, Equatable, Identifiable {
    public var id: String
    /// The block the line belongs to. Empty for the blank line between blocks.
    public var blockID: String
    public var text: String
    /// The elements whose ref is on this line.
    public var refs: [Int]
    public var style: ReaderRowStyle

    public init(id: String, blockID: String, text: String, refs: [Int], style: ReaderRowStyle) {
        self.id = id
        self.blockID = blockID
        self.text = text
        self.refs = refs
        self.style = style
    }
}

/// The page as text to read: headings, paragraphs with their links inline, lists, tables, callouts,
/// images by their alt text, and form controls with their refs. Pure: built from a snapshot, laid out
/// for a width. The value of a protected field is never part of it.
public struct ReaderDocument: Sendable, Equatable {
    public static let minimumMeasure = 24
    public static let maximumMeasure = 76

    public var blocks: [ReaderBlock]

    public init(blocks: [ReaderBlock] = []) {
        self.blocks = blocks
    }

    /// Reads the nodes of any snapshot mode, or its Markdown when it carries no nodes.
    public init(snapshot: Snapshot) {
        if snapshot.nodes.isEmpty, let markdown = snapshot.markdown {
            self.blocks = ReaderBuilder.blocks(markdown: markdown)
        } else {
            var builder = ReaderBuilder()
            builder.flow(snapshot.nodes, as: .prose)
            self.blocks = builder.blocks
        }
    }

    /// Columns a line of text takes in a pane `width` cells wide: 45 to 75 characters reads best.
    public static func measure(for width: Int) -> Int {
        min(max(minimumMeasure, width - 4), maximumMeasure)
    }

    /// The lines of the document in a pane `width` cells wide, with a blank line before headings and
    /// paragraphs.
    public func rows(width: Int) -> [ReaderRow] {
        let measure = Self.measure(for: width)
        var rows: [ReaderRow] = []
        for block in blocks {
            if Self.spacedBefore(block.kind), let last = rows.last, !last.text.isEmpty {
                rows.append(ReaderRow(id: block.id + "~", blockID: "", text: "", refs: [], style: .muted))
            }
            rows += ReaderLayout.lines(of: block, measure: measure)
        }
        return rows
    }

    /// The first line that shows element `number`.
    public static func rowID(showing number: Int, in rows: [ReaderRow]) -> String? {
        rows.first { $0.refs.contains(number) }?.id
    }

    private static func spacedBefore(_ kind: ReaderBlock.Kind) -> Bool {
        switch kind {
        case .heading, .prose: true
        default: false
        }
    }
}

/// Wraps one block into lines.
enum ReaderLayout {
    static func lines(of block: ReaderBlock, measure: Int) -> [ReaderRow] {
        let (first, rest) = prefixes(of: block.kind)
        let style = style(of: block.kind)
        let texts: [String]
        switch block.kind {
        case .tableRow, .image:
            texts = [block.text]
        default:
            texts = wrap(block.text, width: max(8, measure - first.count))
        }
        return texts.enumerated().map { index, line in
            let text = (index == 0 ? first : rest) + line
            let refs = block.kind == .control ? block.refs : block.refs.filter { line.contains("[e\($0)]") }
            let id = index == 0 ? block.id : "\(block.id)#\(index)"
            return ReaderRow(id: id, blockID: block.id, text: text, refs: refs, style: style)
        }
    }

    static func prefixes(of kind: ReaderBlock.Kind) -> (String, String) {
        switch kind {
        case .heading(let level):
            let marks = String(repeating: "#", count: min(max(level, 1), 6)) + " "
            return (marks, String(repeating: " ", count: marks.count))
        case .listItem(let depth):
            let indent = String(repeating: "  ", count: min(depth, 8))
            return (indent + "• ", indent + "  ")
        case .alert:
            return ("▌ [Alert] ", "▌ ")
        case .control:
            return ("", "  ")
        case .prose, .tableRow, .image:
            return ("", "")
        }
    }

    static func style(of kind: ReaderBlock.Kind) -> ReaderRowStyle {
        switch kind {
        case .heading: .heading
        case .control: .control
        case .alert: .alert
        case .image: .muted
        case .prose, .listItem, .tableRow: .prose
        }
    }

    /// Greedy word wrap. A word longer than a line is cut into pieces.
    static func wrap(_ text: String, width: Int) -> [String] {
        var lines: [String] = []
        var line = ""
        for word in text.split(separator: " ").flatMap({ pieces(of: String($0), width: width) }) {
            if line.isEmpty {
                line = word
            } else if line.count + 1 + word.count <= width {
                line += " " + word
            } else {
                lines.append(line)
                line = word
            }
        }
        if !line.isEmpty || lines.isEmpty { lines.append(line) }
        return lines
    }

    private static func pieces(of word: String, width: Int) -> [String] {
        guard word.count > width else { return [word] }
        var pieces: [String] = []
        var rest = Substring(word)
        while !rest.isEmpty {
            pieces.append(String(rest.prefix(width)))
            rest = rest.dropFirst(width)
        }
        return pieces
    }
}
