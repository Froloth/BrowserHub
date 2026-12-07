/// The bytes that turn the previous frame into the next one.
public struct ANSIFrame: Sendable, Equatable {
    public static let empty = Self(bytes: [], dirtyCells: 0)

    public var bytes: [UInt8]
    /// Cells that differ from the previous frame.
    public var dirtyCells: Int

    public var isEmpty: Bool { bytes.isEmpty }
    public var text: String { String(validating: bytes, as: UTF8.self) ?? "" }
}

/// Terminal mode switches used around a session. They are not part of a frame.
public enum ANSIControl {
    /// Alternate screen, hidden cursor, and mouse reports in SGR-1006 form.
    public static let enterScreen = "\u{1B}[?1049h\u{1B}[?25l\u{1B}[?1000h\u{1B}[?1006h"
    public static let leaveScreen = "\u{1B}[?1006l\u{1B}[?1000l\u{1B}[?25h\u{1B}[?1049l"
}

/// Encodes the difference between two cell buffers as cursor moves, SGR changes and text.
///
/// A frame is wrapped in `DECSET 2026` (synchronized update), so a terminal that supports it shows the
/// frame at once. Only cells that changed are written. The cursor is moved only when the next changed
/// cell is not where the cursor already is, and an SGR sequence is sent only when the style changes.
/// Every frame starts and ends with default attributes.
public enum ANSIDiffEncoder {
    public static let beginSynchronizedUpdate = "\u{1B}[?2026h"
    public static let endSynchronizedUpdate = "\u{1B}[?2026l"
    static let clearScreen = "\u{1B}[0m\u{1B}[2J"

    /// - Parameter previous: The buffer the terminal shows now. `nil`, or a buffer of another size,
    ///   clears the screen first.
    public static func encode(previous: CellBuffer?, next: CellBuffer) -> ANSIFrame {
        var writer = Writer()
        var base = previous
        if base?.size != next.size {
            writer.output += clearScreen
            base = CellBuffer(size: next.size)
        }
        guard let base else { return .empty }
        var dirty = 0
        for row in 0..<next.size.rows {
            dirty += writer.writeRow(row, from: base, to: next)
        }
        writer.setStyle(.plain)
        guard !writer.output.isEmpty else { return .empty }
        let text = beginSynchronizedUpdate + writer.output + endSynchronizedUpdate
        return ANSIFrame(bytes: Array(text.utf8), dirtyCells: dirty)
    }

    /// The SGR sequence that selects `style` starting from any state.
    static func sgr(_ style: TUIStyle) -> String {
        var parameters = [0]
        parameters += TextAttributes.sgrTable.filter { style.enabled.contains($0.attribute) }.map(\.parameter)
        if let foreground = style.foreground {
            parameters += foreground.sgrParameters(background: false)
        }
        if let background = style.background {
            parameters += background.sgrParameters(background: true)
        }
        return "\u{1B}[" + parameters.map(String.init).joined(separator: ";") + "m"
    }

    private struct Writer {
        var output = ""
        /// Where the terminal cursor is, when that is known.
        var cursor: CellPoint?
        var style = TUIStyle.plain

        /// Writes the changed cells of one row and returns how many cells differ.
        mutating func writeRow(_ row: Int, from base: CellBuffer, to next: CellBuffer) -> Int {
            var dirty = 0
            var col = 0
            while col < next.size.cols {
                let cell = next[col: col, row: row]
                if cell == base[col: col, row: row] {
                    col += 1
                    continue
                }
                dirty += 1
                if cell.isContinuation {
                    // Its lead cell changed too and was written with it.
                    col += 1
                    continue
                }
                move(to: CellPoint(col: col, row: row))
                setStyle(cell.style)
                output.append(cell.grapheme)
                let width = max(1, Int(cell.width))
                if width == 2, col + 1 < next.size.cols, next[col: col + 1, row: row] != base[col: col + 1, row: row] {
                    dirty += 1
                }
                col += width
                // After the last column the cursor position depends on the terminal's wrap mode.
                cursor = col < next.size.cols ? CellPoint(col: col, row: row) : nil
            }
            return dirty
        }

        mutating func move(to point: CellPoint) {
            guard cursor != point else { return }
            output += "\u{1B}[\(point.row + 1);\(point.col + 1)H"
            cursor = point
        }

        mutating func setStyle(_ next: TUIStyle) {
            guard style != next else { return }
            output += ANSIDiffEncoder.sgr(next)
            style = next
        }
    }
}
