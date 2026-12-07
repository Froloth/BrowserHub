public import Foundation

/// SHA-256 as specified in RFC 6234, section 5.1. Pure: no OS crypto library is involved, so the digest
/// is identical on macOS and Linux.
///
/// Feed bytes with `update`, then read the digest with `hexDigest()`. `hexDigest()` does not consume the hasher.
public struct SHA256: Sendable {
    private static let initialState: [UInt32] = [
        0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19
    ]

    private static let roundConstants: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2
    ]

    private static let blockSize = 64

    private var state = Self.initialState
    private var pending: [UInt8] = []
    private var byteCount: UInt64 = 0
    private var schedule = [UInt32](repeating: 0, count: 64)

    public init() {}

    /// Lowercase hexadecimal digest of `bytes`.
    public static func digestHex(_ bytes: [UInt8]) -> String {
        var hasher = Self()
        hasher.update(bytes)
        return hasher.hexDigest()
    }

    /// Lowercase hexadecimal digest of `data`.
    public static func digestHex(_ data: Data) -> String {
        digestHex([UInt8](data))
    }

    public mutating func update(_ bytes: [UInt8]) {
        byteCount &+= UInt64(bytes.count)
        var index = 0
        if !pending.isEmpty {
            index = min(Self.blockSize - pending.count, bytes.count)
            pending.append(contentsOf: bytes[0..<index])
            guard pending.count == Self.blockSize else { return }
            let block = pending
            pending.removeAll(keepingCapacity: true)
            compress(block[...])
        }
        while bytes.count - index >= Self.blockSize {
            compress(bytes[index..<(index + Self.blockSize)])
            index += Self.blockSize
        }
        pending.append(contentsOf: bytes[index...])
    }

    /// Lowercase hexadecimal digest of everything fed so far.
    public func hexDigest() -> String {
        var closing = self
        let remainder = Int(byteCount % UInt64(Self.blockSize))
        let zeroCount = (Self.blockSize - 9 - remainder + Self.blockSize) % Self.blockSize
        var padding: [UInt8] = [0x80] + [UInt8](repeating: 0, count: zeroCount)
        let bitCount = byteCount &* 8
        for shift in stride(from: 56, through: 0, by: -8) {
            padding.append(UInt8(truncatingIfNeeded: bitCount >> UInt64(shift)))
        }
        closing.update(padding)
        return closing.state.map(Self.hex).joined()
    }

    private static func hex(_ word: UInt32) -> String {
        let digits = Array("0123456789abcdef")
        return String((0..<8).map { digits[Int((word >> UInt32(28 - 4 * $0)) & 0xf)] })
    }

    private static func rotateRight(_ word: UInt32, _ count: UInt32) -> UInt32 {
        (word >> count) | (word << (32 - count))
    }

    private mutating func expandSchedule(_ block: ArraySlice<UInt8>) {
        let start = block.startIndex
        for index in 0..<16 {
            let offset = start + 4 * index
            schedule[index] =
                UInt32(block[offset]) << 24 | UInt32(block[offset + 1]) << 16
                | UInt32(block[offset + 2]) << 8 | UInt32(block[offset + 3])
        }
        for index in 16..<64 {
            let early = schedule[index - 15]
            let late = schedule[index - 2]
            let sigma0 = Self.rotateRight(early, 7) ^ Self.rotateRight(early, 18) ^ (early >> 3)
            let sigma1 = Self.rotateRight(late, 17) ^ Self.rotateRight(late, 19) ^ (late >> 10)
            schedule[index] = schedule[index - 16] &+ sigma0 &+ schedule[index - 7] &+ sigma1
        }
    }

    /// Processes one 64-byte block.
    private mutating func compress(_ block: ArraySlice<UInt8>) {
        expandSchedule(block)
        var va = state[0], vb = state[1], vc = state[2], vd = state[3]
        var ve = state[4], vf = state[5], vg = state[6], vh = state[7]
        for round in 0..<64 {
            let bigSigma1 = Self.rotateRight(ve, 6) ^ Self.rotateRight(ve, 11) ^ Self.rotateRight(ve, 25)
            let choose = (ve & vf) ^ (~ve & vg)
            let temp1 = vh &+ bigSigma1 &+ choose &+ Self.roundConstants[round] &+ schedule[round]
            let bigSigma0 = Self.rotateRight(va, 2) ^ Self.rotateRight(va, 13) ^ Self.rotateRight(va, 22)
            let majority = (va & vb) ^ (va & vc) ^ (vb & vc)
            let temp2 = bigSigma0 &+ majority
            vh = vg
            vg = vf
            vf = ve
            ve = vd &+ temp1
            vd = vc
            vc = vb
            vb = va
            va = temp1 &+ temp2
        }
        let working = [va, vb, vc, vd, ve, vf, vg, vh]
        for index in 0..<8 {
            state[index] = state[index] &+ working[index]
        }
    }
}
