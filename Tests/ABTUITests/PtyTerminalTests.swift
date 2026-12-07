import ABSystem
import ABTUI
import Testing

/// Writes frames of the render actor to a terminal device.
private struct DeviceSink: TerminalOutputSink {
    let device: TerminalDevice

    func write(_ frame: ANSIFrame) async throws {
        try await device.writeFrame(frame.bytes)
    }
}

/// `ABSystem` and `ABTUI` do not know each other. The module that owns both maps one to the other.
private enum TerminalBridge {
    private static let keys: [TerminalKey: TUIKey] = [
        .enter: .enter, .tab: .tab, .backtab: .backtab, .escape: .escape, .backspace: .backspace,
        .delete: .delete, .up: .up, .down: .down, .left: .left, .right: .right, .home: .home, .end: .end,
        .pageUp: .pageUp, .pageDown: .pageDown
    ]

    private static let mouseKinds: [TerminalMouse.Kind: TUIMouseEvent.Kind] = [
        .press: .press, .release: .release, .wheelUp: .wheelUp, .wheelDown: .wheelDown
    ]

    static func event(_ input: TerminalInput) -> TUIEvent {
        switch input {
        case .key(.character(let character)): return .key(.character(character))
        case .key(.control(let character)): return .key(.control(character))
        case .key(let key): return .key(keys[key] ?? .escape)
        case .mouse(let mouse):
            let position = CellPoint(col: mouse.col, row: mouse.row)
            return .mouse(TUIMouseEvent(kind: mouseKinds[mouse.kind] ?? .press, position: position))
        }
    }
}

/// A raw terminal device on a real pseudo-terminal.
private struct PtyRig {
    let pty: PtyPair
    let device: TerminalDevice

    init(cols: Int = 80, rows: Int = 24) throws {
        pty = try PtyPair(cols: cols, rows: rows)
        device = try TerminalDevice(input: pty.terminal, output: pty.terminal)
        try device.enterRawMode()
    }

    /// Types `bytes` on the emulator side and parses what the device reads until `count` inputs came.
    func type(_ bytes: [UInt8], expecting count: Int, from events: AsyncStream<TerminalDevice.Event>) async throws
    -> [TerminalInput] {
        try pty.send(bytes)
        var parser = TerminalInputParser()
        var inputs: [TerminalInput] = []
        for await event in events {
            guard case .input(let chunk) = event else { continue }
            inputs += parser.feed(chunk)
            if inputs.count + (parser.hasPendingBytes ? 1 : 0) >= count { break }
        }
        return inputs + parser.flush()
    }

    /// Reads what the device wrote until `count` bytes came or the terminal stays silent.
    func output(count: Int) throws -> [UInt8] {
        var bytes: [UInt8] = []
        for _ in 0..<50 where bytes.count < count {
            bytes += try pty.receive(waitingMilliseconds: 200)
        }
        return bytes
    }
}

private struct EchoScreen: TUIView {
    var text: SlotID<String>

    var body: some TUIView {
        TextField("type", text: text.binding).id("field")
        SlotScope { Text("echo \($0[text])") }
    }
}

@Suite("Raw terminal on a real pty", .timeLimit(.minutes(1)))
struct PtyTerminalTests {
    private static func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    @Test("raw mode is entered explicitly, restored once and restoring again is harmless")
    func rawModeLifecycle() throws {
        let pty = try PtyPair()
        let device = try TerminalDevice(input: pty.terminal, output: pty.terminal)
        #expect(device.isTerminal)
        #expect(!device.isRawMode)
        #expect(device.restore())
        try device.enterRawMode()
        try device.enterRawMode()
        #expect(device.isRawMode)
        #expect(device.restore())
        #expect(!device.isRawMode)
        #expect(device.restore())
        #expect(!device.isRawMode)
    }

    @Test("keys typed into the pty arrive unchanged and unechoed, and drive a text field")
    func rawKeyRoundTrip() async throws {
        let rig = try PtyRig()
        let typed = Self.bytes("\thé한 \u{1B}[A\u{1B}[Z\u{1B}[5~\u{1B}[6~\u{1B}[H\u{1B}[F\u{1B}OB\u{1B}[1;5C")
            + [0x03, 0x7F, 0x0D] + Self.bytes("\u{1B}[3~\u{1B}")
        let expected: [TerminalKey] = [
            .tab, .character("h"), .character("é"), .character("한"), .character(" "), .up, .backtab,
            .pageUp, .pageDown, .home, .end, .down, .right, .control("c"), .backspace, .enter, .delete, .escape
        ]
        let inputs = try await rig.type(typed, expecting: expected.count, from: rig.device.events())
        #expect(inputs == expected.map { .key($0) })
        // Raw mode echoes nothing back to the emulator.
        #expect(try rig.pty.receive(waitingMilliseconds: 50).isEmpty)

        var store = SlotStore()
        let text = store.makeSlot("")
        var driver = TestDriver(store: store, cols: 20, rows: 2) { EchoScreen(text: text) }
        driver.render()
        for input in inputs.prefix(5) {
            driver.handle(event: TerminalBridge.event(input))
        }
        driver.render()
        #expect(driver.store.value(of: text) == "hé한 ")
        #expect(driver.plainLines() == ["hé한", "echo hé한"])
        #expect(rig.device.restore())
    }

    @Test("SGR mouse reports from the pty become presses, releases and wheel steps")
    func sgrMouse() async throws {
        let rig = try PtyRig()
        let typed = Self.bytes("\u{1B}[<0;11;6M\u{1B}[<0;11;6m\u{1B}[<64;3;4M\u{1B}[<65;3;4M\u{1B}[<35;9;9Mx")
        let inputs = try await rig.type(typed, expecting: 5, from: rig.device.events())
        #expect(inputs == [
            .mouse(TerminalMouse(kind: .press, col: 10, row: 5)),
            .mouse(TerminalMouse(kind: .release, col: 10, row: 5)),
            .mouse(TerminalMouse(kind: .wheelUp, col: 2, row: 3)),
            .mouse(TerminalMouse(kind: .wheelDown, col: 2, row: 3)),
            .key(.character("x"))
        ])
        let wheel = TerminalBridge.event(inputs[2])
        guard case .mouse(let mouse) = wheel else {
            Issue.record("a wheel report did not map to a mouse event")
            return
        }
        #expect(mouse.kind == .wheelUp)
        #expect(mouse.position == CellPoint(col: 2, row: 3))
    }

    @Test("a sequence cut anywhere by the end of a read parses the same")
    func chunkedInput() {
        let bytes = Self.bytes("a\u{1B}[<64;120;45M한\u{1B}[5~\u{1B}OA🙂\u{1B}[Z")
        var whole = TerminalInputParser()
        let expected = whole.feed(bytes)
        #expect(expected.count == 7)
        for cut in 1..<bytes.count {
            var parser = TerminalInputParser()
            let first = parser.feed(Array(bytes[..<cut]))
            let second = parser.feed(Array(bytes[cut...]))
            #expect(first + second == expected, "cut at byte \(cut)")
            #expect(!parser.hasPendingBytes)
        }
        var broken = TerminalInputParser()
        let repaired = broken.feed([0x61, 0xFF, 0x62])
        #expect(repaired == ["a", "\u{FFFD}", "b"].map { .key(.character($0)) })
        #expect(broken.feed([0x1B, 0x5B, 0x39, 0x39, 0x7E, 0x1B]).isEmpty)
        #expect(broken.flush() == [.key(.escape)])
    }

    @Test("the size comes from TIOCGWINSZ and a resize is reported once")
    func windowSize() async throws {
        let rig = try PtyRig(cols: 132, rows: 43)
        #expect(try rig.device.size() == TerminalSize(cols: 132, rows: 43))
        var events = rig.device.events().makeAsyncIterator()
        try rig.pty.resize(cols: 100, rows: 30)
        #expect(await events.next() == .resize(TerminalSize(cols: 100, rows: 30)))
        #expect(try rig.device.size() == TerminalSize(cols: 100, rows: 30))
        // The same size again is no change. The next event is the key typed after it.
        try rig.pty.resize(cols: 100, rows: 30)
        try rig.pty.send(Self.bytes("k"))
        #expect(await events.next() == .input(Self.bytes("k")))
    }

    @Test("a session renders through the device: frames reach the pty inside DECSET 2026 and follow typed keys")
    func synchronizedOutput() async throws {
        let rig = try PtyRig(cols: 24, rows: 3)
        var store = SlotStore()
        let text = store.makeSlot("")
        let size = try rig.device.size()
        let cells = CellSize(cols: size.cols, rows: size.rows)
        let renderer = TUIRenderActor(root: EchoScreen(text: text), sink: DeviceSink(device: rig.device))
        let session = TUISessionActor(store: store, size: cells, renderer: renderer, clock: ContinuousClock())
        await session.start()
        await session.waitUntilIdle()

        var reference = RenderPipeline(root: EchoScreen(text: text))
        let first = reference.render(RenderInput(store: store, dirty: SlotMask(), size: cells))
        let begin = Self.bytes("\u{1B}[?2026h")
        let end = Self.bytes("\u{1B}[?2026l")
        #expect(first.frame.bytes.starts(with: begin))
        #expect(first.frame.bytes.suffix(end.count) == end[...])
        // Raw mode leaves output alone: the pty carries the frame byte for byte.
        #expect(try rig.output(count: first.frame.bytes.count) == first.frame.bytes)

        let inputs = try await rig.type(Self.bytes("\tok"), expecting: 3, from: rig.device.events())
        await session.send(contentsOf: inputs.map(TerminalBridge.event))
        await session.waitUntilIdle()
        #expect(await session.screen.plainLines() == ["ok", "echo ok", ""])
        let update = String(validating: try rig.output(count: 1), as: UTF8.self) ?? ""
        #expect(update.hasPrefix("\u{1B}[?2026h"))
        #expect(update.hasSuffix("\u{1B}[?2026l"))
        // The frame is a diff: after the field, only the two new cells of the echo line are sent.
        #expect(update.contains("\u{1B}[2;6H\u{1B}[0mok"))
        await session.shutdown()
        #expect(rig.device.restore())
    }

    @Test("a closed device ends its event stream and refuses frames; a pipe is no terminal")
    func closedAndNonTerminal() async throws {
        let rig = try PtyRig()
        var events = rig.device.events().makeAsyncIterator()
        rig.device.close()
        #expect(await events.next() == nil)
        #expect(!rig.device.isRawMode)
        await #expect(throws: SystemError.self) {
            try await rig.device.writeFrame([0x41])
        }

        let pipe = try Descriptor.makePipe()
        defer {
            Descriptor.closeQuietly(pipe.readEnd)
            Descriptor.closeQuietly(pipe.writeEnd)
        }
        let plain = try TerminalDevice(input: pipe.readEnd, output: pipe.writeEnd)
        #expect(!plain.isTerminal)
        #expect(throws: SystemError.self) { try plain.enterRawMode() }
        #expect(throws: SystemError.self) { try plain.size() }
        // Frames still go to a pipe. This one leads back to the device's own input.
        var looped = plain.events().makeAsyncIterator()
        try await plain.writeFrame(Self.bytes("frame"))
        #expect(await looped.next() == .input(Self.bytes("frame")))
        plain.close()
    }
}
