import ABCore
import ABProtocol
import Testing

/// SplitMix64. The same sequence on every run and every platform, so a failure names inputs that can be
/// produced again.
struct ProtocolFuzzGenerator: RandomNumberGenerator {
    static let textPieces = [
        "", "a", "id", "\"", "\\", "\n", "\r", "\t", "\u{0}", "\u{1B}[2J", "한글", "🙂", "\u{2028}", "é", "</script>",
        "{", "}", "[", ",", ":", " ", "@e1", "default"
    ]

    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &self)
    }

    mutating func pick<Item>(_ items: [Item]) -> Item {
        items[int(0...(items.count - 1))]
    }

    mutating func chance(_ oneIn: Int) -> Bool {
        int(1...oneIn) == 1
    }

    mutating func text() -> String {
        (0..<int(0...4)).map { _ in pick(Self.textPieces) }.joined()
    }

    /// Any JSON value. Numbers are whole or quarters, so their text form is exact.
    mutating func json(depth: Int = 2) -> JSONValue {
        switch int(0...(depth > 0 ? 6 : 4)) {
        case 0: return .null
        case 1: return .bool(chance(2))
        case 2: return .number(Double(int(-100_000...100_000)))
        case 3: return .number(Double(int(-8...8)) / 4)
        case 4: return .string(text())
        case 5: return .array((0..<int(0...3)).map { _ in json(depth: depth - 1) })
        default: return object(depth: depth - 1)
        }
    }

    mutating func object(depth: Int = 1) -> JSONValue {
        var members: [String: JSONValue] = [:]
        for _ in 0..<int(0...3) {
            members[text()] = json(depth: depth)
        }
        return .object(members)
    }

    /// A copy of `bytes` with one kind of damage: a changed byte, a cut, an insertion, or a lost end.
    mutating func damaged(_ bytes: [UInt8]) -> [UInt8] {
        var result = bytes
        guard !result.isEmpty else { return [UInt8(truncatingIfNeeded: next())] }
        let index = int(0...(result.count - 1))
        switch int(0...3) {
        case 0: result[index] = UInt8(truncatingIfNeeded: next())
        case 1: result.removeSubrange(index..<min(result.count, index + int(1...6)))
        case 2: result.insert(contentsOf: (0..<int(1...4)).map { _ in UInt8(truncatingIfNeeded: next()) }, at: index)
        default: result.removeSubrange(index...)
        }
        return result
    }
}

/// Seeded fuzzing of the wire: frames, the codec, the catalog check and the typed params of the pixel
/// view. Every test runs the same inputs each time; none may crash, and failures are always typed.
@Suite struct FuzzProtocolTests {
    static let iterations = 1500

    private static func request(_ random: inout ProtocolFuzzGenerator) -> RPCRequest {
        let method = random.chance(4) ? random.text() : random.pick(RPCMethod.allCases).rawValue
        // `nil` here must be the absent params, not the JSON null literal.
        let params: JSONValue? = random.chance(5) ? Optional<JSONValue>.none : random.object(depth: 2)
        return RPCRequest(id: random.int(-5...1_000_000), method: method, params: params)
    }

    // MARK: - Frames and codec

    @Test func requestsSurviveTheWireWhereverItIsCut() throws {
        var random = ProtocolFuzzGenerator(seed: 0xF2B4_0001)
        var sent = 0
        while sent < Self.iterations {
            let requests = (0..<random.int(1...8)).map { _ in Self.request(&random) }
            sent += requests.count
            var stream: [UInt8] = []
            for request in requests {
                let frame = try RPCCodec.encode(request)
                // A frame is one line: whatever a string holds, the newline is the delimiter only.
                #expect(!frame.contains(DelimitedFramer.newline))
                stream += frame + [DelimitedFramer.newline]
            }
            var framer = DelimitedFramer(delimiter: DelimitedFramer.newline, maxFrameLength: 64 * 1024)
            var received: [RPCRequest] = []
            var offset = 0
            while offset < stream.count {
                let end = min(stream.count, offset + random.int(0...40))
                for frame in try framer.append(stream[offset..<end]) {
                    received.append(try RPCCodec.decodeRequest(frame))
                }
                offset = end
            }
            #expect(received == requests)
            #expect(framer.bufferedByteCount == 0)
        }
    }

    @Test func aFrameOverTheLimitEndsTheStreamWithATypedError() throws {
        var random = ProtocolFuzzGenerator(seed: 0xF2B4_0002)
        for _ in 0..<Self.iterations {
            let frame = try RPCCodec.encode(Self.request(&random))
            let limit = random.int(1...(frame.count + 8))
            var framer = DelimitedFramer(delimiter: DelimitedFramer.newline, maxFrameLength: limit)
            var failure: DelimitedFramer.FramingError?
            var frames: [[UInt8]] = []
            do {
                frames = try framer.append(frame + [DelimitedFramer.newline])
            } catch {
                failure = error
            }
            if frame.count > limit {
                #expect(failure == .frameTooLarge(limit: limit) && frames.isEmpty)
            } else {
                #expect(failure == nil && frames == [frame])
            }
        }
    }

    @Test func damagedFramesDecodeOrFailWithTheRightError() throws {
        var random = ProtocolFuzzGenerator(seed: 0xF2B4_0003)
        var survived = 0
        for _ in 0..<Self.iterations {
            let request = try RPCCodec.encode(Self.request(&random))
            let noise = (0..<random.int(0...40)).map { _ in UInt8(truncatingIfNeeded: random.next()) }
            let frame = random.chance(6) ? noise : random.damaged(request)
            do {
                let decoded = try RPCCodec.decodeRequest(frame)
                #expect(decoded.jsonrpc == "2.0")
                survived += 1
            } catch {
                #expect(error.code == .invalidArguments)
                // The answer to a bad frame never repeats the frame.
                #expect(error.message.utf8.count < 64)
            }
            do {
                _ = try RPCCodec.decodeResponse(frame)
            } catch {
                #expect(error.code == .daemonUnreachable)
            }
            do {
                _ = try RPCCodec.decodeEventFrame(frame)
            } catch {
                #expect(error.code == .daemonUnreachable)
            }
        }
        #expect(survived > 0 && survived < Self.iterations)
    }

    @Test func responsesAndEventFramesRoundTrip() throws {
        var random = ProtocolFuzzGenerator(seed: 0xF2B4_0004)
        for _ in 0..<Self.iterations {
            let result = random.object(depth: 2)
            let response = RPCResponse(id: random.chance(8) ? nil : random.int(0...9999), result: result)
            #expect(try RPCCodec.decodeResponse(try RPCCodec.encode(response)).get() == result)

            let hint = random.chance(2) ? random.text() : nil
            let failure = ABError(random.pick(ErrorCode.allCases), random.text(), hint: hint)
            let refused = try RPCCodec.decodeResponse(try RPCCodec.encode(RPCResponse(id: 1, error: failure)))
            #expect(throws: failure) { try refused.get() }

            var event = SessionEvent(random.pick(SessionEventKind.allCases), session: .default, tab: .first)
            event.seq = UInt64(random.int(0...1_000_000))
            event.timestampMs = Int64(random.int(0...2_000_000_000_000))
            event.text = random.chance(2) ? random.text() : nil
            event.url = random.chance(2) ? random.text() : nil
            let frame = try RPCCodec.encode(EventStreamFrame(event: event))
            #expect(!frame.contains(DelimitedFramer.newline))
            #expect(try RPCCodec.decodeEventFrame(frame).event == event)
        }
    }

    // MARK: - CommandCatalog

    private static func value(_ kind: CommandParameter.Kind, _ random: inout ProtocolFuzzGenerator) -> JSONValue {
        switch kind {
        case .string: .string(random.text())
        case .integer: .number(Double(random.int(-50...5000)))
        case .boolean: .bool(random.chance(2))
        case .number: .number(Double(random.int(-80...80)) / 4)
        case .stringList: .array((0..<random.int(0...3)).map { _ in .string(random.text()) })
        }
    }

    /// A value that is certainly not of `kind`.
    private static func mismatch(_ kind: CommandParameter.Kind, _ random: inout ProtocolFuzzGenerator) -> JSONValue {
        switch kind {
        case .string: random.pick([.number(3), .bool(true), .array([]), .object([:])])
        case .integer: random.pick([.string("7"), .number(1.5), .array([.number(1)]), .object([:])])
        case .boolean: random.pick([.string("true"), .array([]), .object([:])])
        case .number: random.pick([.string("1.5"), .bool(false), .array([.number(1)])])
        case .stringList: random.pick([.string("a,b"), .array([.number(1)]), .array([.string("a"), .null]), .number(2)])
        }
    }

    /// Checks the catalog against a model written from the descriptors alone: params pass exactly when
    /// they are an object with no unknown key, every required parameter, and every value of its kind.
    @Test func catalogValidationAcceptsExactlyWhatTheDescriptorsAllow() {
        var random = ProtocolFuzzGenerator(seed: 0xF2B4_0005)
        var accepted = 0
        for _ in 0..<(Self.iterations * 2) {
            let method = random.pick(RPCMethod.allCases)
            let descriptor = CommandCatalog.descriptor(for: method)
            var members: [String: JSONValue] = [:]
            var isValid = true
            for parameter in descriptor.parameters {
                switch random.int(0...11) {
                case 0:
                    isValid = isValid && !parameter.isRequired
                case 1:
                    members[parameter.name] = .null
                    isValid = isValid && !parameter.isRequired
                case 2:
                    members[parameter.name] = Self.mismatch(parameter.kind, &random)
                    isValid = false
                default:
                    members[parameter.name] = Self.value(parameter.kind, &random)
                }
            }
            if random.chance(12) {
                members["no-such-" + random.text()] = random.json(depth: 1)
                isValid = false
            }
            var failure: ABError?
            do {
                try CommandCatalog.validate(.object(members), for: method)
            } catch {
                failure = error
            }
            #expect((failure == nil) == isValid, "\(method.rawValue) \(members.keys.sorted())")
            #expect(failure == nil || failure?.code == .invalidArguments)
            #expect(failure?.message.contains(method.rawValue) ?? true)
            accepted += isValid ? 1 : 0
        }
        #expect(accepted > Self.iterations / 4)
    }

    @Test func catalogValidationRefusesParamsThatAreNoObject() {
        var random = ProtocolFuzzGenerator(seed: 0xF2B4_0006)
        for _ in 0..<Self.iterations {
            let method = random.pick(RPCMethod.allCases)
            let needsParams = CommandCatalog.descriptor(for: method).parameters.contains(where: \.isRequired)
            let shapes: [JSONValue?] = [nil, .null, .bool(true), .number(1), .string(random.text()), .array([])]
            let params = random.pick(shapes)
            var failure: ABError?
            do {
                try CommandCatalog.validate(params, for: method)
            } catch {
                failure = error
            }
            let isAbsent = params == nil || params == .null
            #expect((failure == nil) == (isAbsent && !needsParams), "\(method.rawValue)")
            #expect(failure == nil || failure?.code == .invalidArguments)
        }
    }

}

/// Seeded fuzzing of the typed params of the pixel view: what decodes is checked, and what is checked
/// holds values a browser can take.
@Suite struct FuzzPixelParamsTests {
    static let iterations = FuzzProtocolTests.iterations
    private static let secret = "fuzz-s3cret-text"

    private static func pointerParams(_ random: inout ProtocolFuzzGenerator) -> JSONValue {
        let numbers: [JSONValue] = [
            .number(0), .number(12.5), .number(-3), .number(4096), .string("7"), .null, .bool(true)
        ]
        var members: [String: JSONValue] = [
            "session": random.chance(9) ? .string(random.text()) : "default",
            "owner": random.chance(9) ? .string(random.text()) : "tui-1",
            "action": .string(random.chance(9) ? random.text() : random.pick(HumanAction.allCases).rawValue)
        ]
        let optional: [(String, [JSONValue])] = [
            ("x", numbers), ("y", numbers), ("deltaY", numbers), ("text", [.string(secret), .number(1)]),
            ("target", ["@e2", "css=#a", "nonsense", .number(2)]), ("key", ["Enter", .bool(false)]),
            ("url", ["https://example.test/", "javascript:alert(1)"]), ("tab", ["t1", "tab", .number(1)])
        ]
        for (name, values) in optional where random.chance(3) {
            members[name] = random.pick(values)
        }
        return .object(members)
    }

    @Test func humanInputParamsDecodeValidateAndNeverLeakTheText() throws {
        var random = ProtocolFuzzGenerator(seed: 0xF2B4_0007)
        var valid = 0
        for _ in 0..<Self.iterations {
            let raw = Self.pointerParams(&random)
            let params: HumanInputParams
            do {
                params = try raw.decode(HumanInputParams.self)
            } catch {
                #expect(!"\(error)".contains(Self.secret))
                continue
            }
            #expect(!"\(params)".contains(Self.secret) && !params.redactedSummary.contains(Self.secret))
            do {
                try params.validated()
            } catch {
                #expect(error.code == .invalidArguments)
                #expect(!"\(error)".contains(Self.secret))
                continue
            }
            valid += 1
            // What passes holds a point a browser can take.
            if params.action == .mouseClick {
                #expect((params.x ?? -1) >= 0 && (params.y ?? -1) >= 0)
            }
            let isFinite = [params.x, params.y, params.deltaY].compactMap(\.self).allSatisfy(\.isFinite)
            #expect(isFinite)
            #expect(try JSONValue(encoding: params).decode(HumanInputParams.self) == params)
        }
        #expect(valid > 0)
    }

    @Test func screencastParamsDecodeAndStayInRange() throws {
        var random = ProtocolFuzzGenerator(seed: 0xF2B4_0008)
        var valid = 0
        for _ in 0..<Self.iterations {
            var members: [String: JSONValue] = [
                "session": "default",
                "action": .string(random.chance(9) ? random.text() : random.pick(ScreencastAction.allCases).rawValue)
            ]
            for name in ["maxWidth", "maxHeight", "quality"] where random.chance(3) {
                members[name] = random.pick([.number(Double(random.int(-10...5000))), .number(0.5), .string("800")])
            }
            guard let params = try? JSONValue.object(members).decode(ScreencastParams.self) else { continue }
            do {
                try params.validated()
            } catch {
                #expect(error.code == .invalidArguments)
                continue
            }
            valid += 1
            let sizes = [params.maxWidth, params.maxHeight].compactMap(\.self)
            let isInRange = sizes.allSatisfy { ScreencastParams.dimensionRange.contains($0) }
                && params.quality.map { ScreencastParams.qualityRange.contains($0) } ?? true
            #expect(isInRange)
            #expect(params.action == .start || (sizes.isEmpty && params.quality == nil))
            #expect(try JSONValue(encoding: params).decode(ScreencastParams.self) == params)
        }
        #expect(valid > Self.iterations / 20)
    }
}
