/// A key press as a terminal reports it.
public enum TerminalKey: Sendable, Hashable {
    case character(Character)
    case enter
    case tab
    case backtab
    case escape
    case backspace
    case delete
    case up
    case down
    case left
    case right
    case home
    case end
    case pageUp
    case pageDown
    /// Ctrl together with a letter or one of `@ [ \ ] ^ _`. The letter is lowercase.
    case control(Character)
}

/// A mouse report in SGR form (`DECSET 1006`). Columns and rows count from zero.
public struct TerminalMouse: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case press
        case release
        case wheelUp
        case wheelDown
    }

    public var kind: Kind
    public var col: Int
    public var row: Int

    public init(kind: Kind, col: Int, row: Int) {
        self.kind = kind
        self.col = col
        self.row = row
    }
}

public enum TerminalInput: Sendable, Equatable {
    case key(TerminalKey)
    case mouse(TerminalMouse)
}

/// Turns the bytes a terminal in raw mode sends into keys and mouse reports.
///
/// The parser is a value and does no I/O. Bytes may arrive in any chunks: a sequence cut by the end of
/// a chunk waits for the next one. An Escape key is a single `ESC` byte, which is also how every
/// sequence starts, so a trailing `ESC` waits too. Call `flush()` when no more bytes are on the way to
/// get it as `.escape`.
public struct TerminalInputParser: Sendable {
    private enum Step {
        /// The bytes at the start of the buffer are not a whole sequence yet.
        case incomplete
        case consumed(Int, [TerminalInput])
    }

    private static let escape: UInt8 = 0x1B

    private static let finals: [UInt8: TerminalKey] = [
        UInt8(ascii: "A"): .up, UInt8(ascii: "B"): .down, UInt8(ascii: "C"): .right, UInt8(ascii: "D"): .left,
        UInt8(ascii: "H"): .home, UInt8(ascii: "F"): .end, UInt8(ascii: "Z"): .backtab
    ]

    /// Keys of the form `CSI number ~`.
    private static let numbered: [Int: TerminalKey] = [
        1: .home, 7: .home, 3: .delete, 4: .end, 8: .end, 5: .pageUp, 6: .pageDown
    ]

    private var buffer: [UInt8] = []

    public init() {}

    /// True while bytes of an unfinished sequence are held back.
    public var hasPendingBytes: Bool { !buffer.isEmpty }

    public mutating func feed(_ bytes: [UInt8]) -> [TerminalInput] {
        buffer += bytes
        var inputs: [TerminalInput] = []
        var start = 0
        scan: while start < buffer.count {
            switch step(at: start) {
            case .incomplete:
                break scan
            case let .consumed(count, parsed):
                inputs += parsed
                start += count
            }
        }
        buffer.removeFirst(start)
        return inputs
    }

    /// Ends the input: a held `ESC` becomes the Escape key and any other unfinished bytes are dropped.
    public mutating func flush() -> [TerminalInput] {
        defer { buffer = [] }
        return buffer.first == Self.escape ? [.key(.escape)] : []
    }

    private func step(at start: Int) -> Step {
        let byte = buffer[start]
        if byte == Self.escape { return escapeSequence(at: start) }
        if byte >= 0x20, byte != 0x7F { return text(at: start) }
        return .consumed(1, [.key(Self.controlKey(byte))])
    }

    private static func controlKey(_ byte: UInt8) -> TerminalKey {
        switch byte {
        case 0x0D, 0x0A: return .enter
        case 0x09: return .tab
        case 0x7F, 0x08: return .backspace
        case 0x00: return .control("@")
        case 0x01...0x1A: return .control(Character(Unicode.Scalar(byte + 0x60)))
        default: return .control(Character(Unicode.Scalar(byte + 0x40)))
        }
    }

    private func escapeSequence(at start: Int) -> Step {
        guard start + 1 < buffer.count else { return .incomplete }
        switch buffer[start + 1] {
        case UInt8(ascii: "["):
            return controlSequence(at: start)
        case UInt8(ascii: "O"):
            // Arrow and Home/End keys in application cursor mode.
            guard start + 2 < buffer.count else { return .incomplete }
            return .consumed(3, Self.finals[buffer[start + 2]].map { [.key($0)] } ?? [])
        default:
            // Escape followed by something that starts no sequence: the key itself.
            return .consumed(1, [.key(.escape)])
        }
    }

    /// `ESC [`, parameter bytes, intermediate bytes and one final byte.
    private func controlSequence(at start: Int) -> Step {
        var index = start + 2
        while index < buffer.count, (0x20...0x3F).contains(buffer[index]) {
            index += 1
        }
        guard index < buffer.count else { return .incomplete }
        let final = buffer[index]
        let count = index - start + 1
        guard (0x40...0x7E).contains(final) else { return .consumed(count, []) }
        let parameters = String(validating: buffer[(start + 2)..<index], as: UTF8.self) ?? ""
        if parameters.hasPrefix("<") {
            return .consumed(count, Self.mouse(parameters.dropFirst(), final).map { [.mouse($0)] } ?? [])
        }
        if final == UInt8(ascii: "~") {
            let number = parameters.split(separator: ";").first.flatMap { Int($0) } ?? 0
            return .consumed(count, Self.numbered[number].map { [.key($0)] } ?? [])
        }
        // A modifier, as in `ESC [ 1 ; 5 A`, does not change which key it is.
        return .consumed(count, Self.finals[final].map { [.key($0)] } ?? [])
    }

    /// `ESC [ < button ; column ; row` and `M` for a press or `m` for a release.
    private static func mouse(_ parameters: Substring, _ final: UInt8) -> TerminalMouse? {
        let fields = parameters.split(separator: ";").compactMap { Int($0) }
        guard fields.count == 3, fields[1] >= 1, fields[2] >= 1 else { return nil }
        let isPress = final == UInt8(ascii: "M")
        guard isPress || final == UInt8(ascii: "m") else { return nil }
        let button = fields[0]
        var kind = isPress ? TerminalMouse.Kind.press : .release
        if button & 64 != 0 {
            guard isPress, button & 3 < 2 else { return nil }
            kind = button & 3 == 0 ? .wheelUp : .wheelDown
        } else if button & 32 != 0 {
            // Motion while a button is held.
            return nil
        }
        return TerminalMouse(kind: kind, col: fields[1] - 1, row: fields[2] - 1)
    }

    /// A run of printable bytes. A UTF-8 sequence cut by the end of the buffer stays for the next chunk.
    private func text(at start: Int) -> Step {
        var end = start
        while end < buffer.count, buffer[end] >= 0x20, buffer[end] != 0x7F {
            let length = Self.sequenceLength(buffer[end])
            if end + length > buffer.count { break }
            end += length
        }
        guard end > start else { return .incomplete }
        return .consumed(end - start, Self.decode(buffer[start..<end]).map { .key(.character($0)) })
    }

    /// UTF-8 to text. Bytes that are not UTF-8 become U+FFFD, so nothing typed is silently lost.
    private static func decode(_ bytes: ArraySlice<UInt8>) -> String {
        if let valid = String(validating: bytes, as: UTF8.self) { return valid }
        var text = ""
        var codec = UTF8()
        var iterator = bytes.makeIterator()
        while true {
            switch codec.decode(&iterator) {
            case .scalarValue(let scalar): text.unicodeScalars.append(scalar)
            case .error: text.unicodeScalars.append("\u{FFFD}")
            case .emptyInput: return text
            }
        }
    }

    private static func sequenceLength(_ lead: UInt8) -> Int {
        switch lead {
        case 0xC0...0xDF: return 2
        case 0xE0...0xEF: return 3
        case 0xF0...0xF7: return 4
        default: return 1
        }
    }
}
