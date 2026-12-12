/// SHA-1 as specified in RFC 3174, used only for the `Sec-WebSocket-Accept` check of RFC 6455.
///
/// Pure: no OS crypto library is involved, so the result is identical on macOS and Linux. SHA-1 is not
/// collision resistant; the WebSocket handshake uses it as a checksum, not for security.
enum SHA1 {
    private static let initialState: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476, 0xC3D2_E1F0]

    /// The 20-byte digest of `message`.
    static func digest(_ message: [UInt8]) -> [UInt8] {
        var padded = message
        padded.append(0x80)
        while padded.count % 64 != 56 {
            padded.append(0)
        }
        let bitLength = UInt64(message.count) &* 8
        for shift in stride(from: 56, through: 0, by: -8) {
            padded.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift)))
        }
        var state = initialState
        for blockStart in stride(from: 0, to: padded.count, by: 64) {
            compress(padded[blockStart..<blockStart + 64], into: &state)
        }
        return state.flatMap { word in
            [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: word >> UInt32($0)) }
        }
    }

    private static func compress(_ block: ArraySlice<UInt8>, into state: inout [UInt32]) {
        var words = [UInt32](repeating: 0, count: 80)
        for index in 0..<16 {
            let base = block.startIndex + index * 4
            words[index] =
                UInt32(block[base]) << 24 | UInt32(block[base + 1]) << 16
                | UInt32(block[base + 2]) << 8 | UInt32(block[base + 3])
        }
        for index in 16..<80 {
            words[index] = rotateLeft(words[index - 3] ^ words[index - 8] ^ words[index - 14] ^ words[index - 16], 1)
        }
        var work = state
        for index in 0..<80 {
            let mixed = roundFunction(index, work[1], work[2], work[3])
            let next = rotateLeft(work[0], 5) &+ mixed &+ work[4] &+ words[index]
            work[4] = work[3]
            work[3] = work[2]
            work[2] = rotateLeft(work[1], 30)
            work[1] = work[0]
            work[0] = next
        }
        for index in 0..<5 {
            state[index] = state[index] &+ work[index]
        }
    }

    /// The round's boolean function plus its additive constant.
    private static func roundFunction(_ round: Int, _ second: UInt32, _ third: UInt32, _ fourth: UInt32) -> UInt32 {
        switch round {
        case 0..<20: ((second & third) | (~second & fourth)) &+ 0x5A82_7999
        case 20..<40: (second ^ third ^ fourth) &+ 0x6ED9_EBA1
        case 40..<60: ((second & third) | (second & fourth) | (third & fourth)) &+ 0x8F1B_BCDC
        default: (second ^ third ^ fourth) &+ 0xCA62_C1D6
        }
    }

    private static func rotateLeft(_ value: UInt32, _ count: UInt32) -> UInt32 {
        (value << count) | (value >> (32 - count))
    }
}

/// Standard Base64 (RFC 4648, section 4) with padding.
enum Base64 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

    static func encode(_ bytes: [UInt8]) -> String {
        var output = ""
        output.reserveCapacity((bytes.count + 2) / 3 * 4)
        var index = 0
        while index < bytes.count {
            let chunk = bytes[index..<min(index + 3, bytes.count)]
            var group: UInt32 = 0
            for (offset, byte) in chunk.enumerated() {
                group |= UInt32(byte) << UInt32(16 - 8 * offset)
            }
            for position in 0..<4 {
                if position <= chunk.count {
                    output.append(alphabet[Int((group >> UInt32(18 - 6 * position)) & 0x3F)])
                } else {
                    output.append("=")
                }
            }
            index += 3
        }
        return output
    }
}
