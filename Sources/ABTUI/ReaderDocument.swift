public import ABCore
import TerminalUI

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
        /// The one line that stands for the navigation before the main content in focus mode.
        case fold(collapsedLines: Int, expanded: Bool)
    }

    /// The landmark a block sits in: the main content, the chrome around it, or neither.
    public enum Landmark: Sendable, Equatable {
        case main
        case chrome
        case other
    }

    /// What focus mode needs to know of a block beyond its kind.
    public struct Traits: OptionSet, Sendable, Equatable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        /// The block is part of the site search: a `search` landmark or a `searchbox`.
        public static let search = Self(rawValue: 1 << 0)
        /// The block is a field that takes text: a textbox, a searchbox or a textarea.
        public static let textInput = Self(rawValue: 1 << 1)
    }

    public var id: String
    public var kind: Kind
    public var text: String
    /// The numbers of the `@eN` elements inside the block, in document order.
    public var refs: [Int]
    public var landmark: Landmark
    /// The image of an `image` block that the reader can draw inline. Nil for a frame and every other block.
    public var imageSlot: ReaderImageSlotRef?
    public var traits: Traits

    public init(
        id: String, kind: Kind, text: String, refs: [Int] = [], landmark: Landmark = .other,
        imageSlot: ReaderImageSlotRef? = nil, traits: Traits = []
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.refs = refs
        self.landmark = landmark
        self.imageSlot = imageSlot
        self.traits = traits
    }
}

/// How a line of the reader view is drawn.
public enum ReaderRowStyle: Sendable, Equatable {
    case heading
    case prose
    case control
    case alert
    case muted
    /// The focus-mode fold line.
    case fold
    /// An option of an open select popover, and the one under its cursor.
    case option
    case activeOption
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
    /// Set when the line stands for an inline image: the pane draws it `reservedRows` lines high.
    public var imageSlot: ReaderImageSlotRef?

    public init(
        id: String, blockID: String, text: String, refs: [Int], style: ReaderRowStyle,
        imageSlot: ReaderImageSlotRef? = nil
    ) {
        self.id = id
        self.blockID = blockID
        self.text = text
        self.refs = refs
        self.style = style
        self.imageSlot = imageSlot
    }

    /// The terminal lines the row takes: the reserved height of an image slot, one for any other line.
    public var height: Int {
        imageSlot?.reservedRows ?? 1
    }
}

/// The page as text to read: headings, paragraphs with their links inline, lists, tables, callouts,
/// images by their alt text, and form controls with their refs. Pure: built from a snapshot, laid out
/// for a width. The value of a protected field is never part of it.
public struct ReaderDocument: Sendable, Equatable {
    public static let minimumMeasure = 24
    public static let maximumMeasure = 72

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
        rows(width: width, focusMode: false, chromeExpanded: false)
    }

    /// The lines of the document, with the chrome before the main content and the page tools above the
    /// text each folded into one line when `focusMode` is on and the fold is safe (see
    /// `foldedBlocks(measure:chromeExpanded:toolsExpanded:)`). Unless `imageMode` is `.off`, each image is
    /// one row that the pane draws as a slot of fixed height.
    public func rows(
        width: Int, focusMode: Bool, chromeExpanded: Bool, toolsExpanded: Bool = false,
        imageMode: ReaderImageMode = .off
    ) -> [ReaderRow] {
        let measure = Self.measure(for: width)
        let shown = focusMode
            ? foldedBlocks(measure: measure, chromeExpanded: chromeExpanded, toolsExpanded: toolsExpanded) : blocks
        var rows: [ReaderRow] = []
        for block in shown {
            if Self.spacedBefore(block.kind), let last = rows.last, !last.text.isEmpty {
                rows.append(ReaderRow(id: block.id + "~", blockID: "", text: "", refs: [], style: .muted))
            }
            if imageMode != .off, let slot = block.imageSlot {
                // A linked image keeps the ref of its link, so it takes focus and a click follows the link.
                rows.append(
                    ReaderRow(
                        id: block.id, blockID: block.id, text: ReaderLayout.imageMark + slot.alt, refs: block.refs,
                        style: .muted, imageSlot: slot))
            } else {
                rows += ReaderLayout.lines(of: block, measure: measure)
            }
        }
        return rows
    }

    /// The highest row that can be at the top of a pane `height` lines high with the last line still in
    /// view, counting an image slot as all the lines it takes. Without slots, the top that fills the pane.
    public static func maxScrollTop(heights: [Int], viewportHeight height: Int) -> Int {
        var lines = 0
        for index in heights.indices.reversed() {
            lines += heights[index]
            if lines > max(1, height) { return min(index + 1, heights.count - 1) }
        }
        return 0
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
    /// The mark before the alt text of an image the reader shows as one line, and in its slot header.
    static let imageMark = "▣ "

    static func lines(of block: ReaderBlock, measure: Int) -> [ReaderRow] {
        let (first, rest) = block.imageSlot == nil ? prefixes(of: block.kind) : (imageMark, "  ")
        let style = style(of: block.kind)
        let prefixWidth = max(GraphemeWidth.width(of: first), GraphemeWidth.width(of: rest))
        let texts = wrap(block.text, width: max(8, measure - prefixWidth))
        var refs = texts.map { line in
            block.kind == .control ? block.refs : block.refs.filter { shows($0, in: line) }
        }
        // A ref that no line shows whole, such as a button cut across two lines, stays on the first line.
        let lost = block.refs.filter { ref in !refs.contains { $0.contains(ref) } }
        if !lost.isEmpty { refs[0] = block.refs.filter { lost.contains($0) || refs[0].contains($0) } }
        return texts.enumerated().map { index, line in
            let id = index == 0 ? block.id : "\(block.id)#\(index)"
            return ReaderRow(
                id: id, blockID: block.id, text: (index == 0 ? first : rest) + line, refs: refs[index], style: style)
        }
    }

    /// True when `line` carries the mark of element `number`: `[e3]` or the `· e3 ]` of a button.
    private static func shows(_ number: Int, in line: String) -> Bool {
        line.contains("[e\(number)]") || line.contains("· e\(number) ]")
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
        case .control, .fold:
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
        case .fold: .fold
        case .prose, .listItem, .tableRow: .prose
        }
    }
}
