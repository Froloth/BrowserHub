import Testing

@testable import ABTUI

/// True when every wide grapheme has its continuation cell and every continuation cell has its lead.
private func hasNoTornGlyph(_ buffer: CellBuffer) -> Bool {
    for row in 0..<buffer.size.rows {
        for col in 0..<buffer.size.cols {
            let cell = buffer[col: col, row: row]
            if cell.width == 2 {
                guard col + 1 < buffer.size.cols, buffer[col: col + 1, row: row].isContinuation else { return false }
            }
            if cell.isContinuation {
                guard col > 0, buffer[col: col - 1, row: row].width == 2 else { return false }
            }
        }
    }
    return true
}

@Suite struct CellBufferTests {
    private static func put(_ buffer: inout CellBuffer, _ grapheme: Character, at col: Int, clip: CellRect? = nil) {
        let width = GraphemeWidth.width(of: grapheme)
        let point = CellPoint(col: col, row: 0)
        buffer.put(grapheme, width: width, at: point, style: .plain, clip: clip ?? buffer.bounds)
    }

    @Test func aWideGraphemeTakesALeadAndAContinuationCell() {
        var buffer = CellBuffer(size: CellSize(cols: 6, rows: 1))
        Self.put(&buffer, "한", at: 1)
        #expect(buffer[col: 1, row: 0] == Cell(grapheme: "한", width: 2))
        #expect(buffer[col: 2, row: 0].isContinuation)
        #expect(buffer[col: 2, row: 0].width == 0)
        #expect(buffer.plainLines() == [" 한"])
        #expect(buffer.plainLines(keepTrailingSpaces: true) == [" 한   "])
    }

    @Test func aWideGraphemeCutByAnEdgeBecomesASpace() {
        var buffer = CellBuffer(size: CellSize(cols: 6, rows: 1))
        Self.put(&buffer, "한", at: 5)
        #expect(buffer[col: 5, row: 0] == Cell.blank)

        Self.put(&buffer, "글", at: 2, clip: CellRect(col: 0, row: 0, cols: 3, rows: 1))
        #expect(buffer[col: 2, row: 0] == Cell.blank)
        #expect(!buffer[col: 3, row: 0].isContinuation)
        #expect(hasNoTornGlyph(buffer))
    }

    @Test func writingOverHalfAWideGraphemeBlanksTheOtherHalf() {
        var buffer = CellBuffer(size: CellSize(cols: 6, rows: 1))
        Self.put(&buffer, "한", at: 1)
        Self.put(&buffer, "x", at: 2)
        #expect(buffer.plainLines() == ["  x"])
        #expect(hasNoTornGlyph(buffer))

        Self.put(&buffer, "한", at: 1)
        Self.put(&buffer, "y", at: 1)
        #expect(buffer.plainLines() == [" y"])
        #expect(!buffer[col: 2, row: 0].isContinuation)

        Self.put(&buffer, "한", at: 0)
        Self.put(&buffer, "글", at: 1)
        #expect(buffer.plainLines() == [" 글"])
        #expect(hasNoTornGlyph(buffer))
    }

    @Test func writesOutsideTheBufferAreIgnored() {
        var buffer = CellBuffer(size: CellSize(cols: 2, rows: 1))
        Self.put(&buffer, "a", at: -1)
        Self.put(&buffer, "b", at: 2)
        buffer.put("c", width: 1, at: CellPoint(col: 0, row: 4), style: .plain, clip: buffer.bounds)
        #expect(buffer == CellBuffer(size: CellSize(cols: 2, rows: 1)))
    }

    @Test func aFrameNarrowerThanItsTextLeavesNoHalfGlyph() {
        var driver = TestDriver(cols: 8, rows: 2) {
            VStack {
                // A button does not wrap, so the frame cuts it.
                Button("가나다") { _ in }.frame(width: 5)
                Button("a가나") { _ in }.frame(width: 4)
            }
        }
        driver.render()
        #expect(driver.plainLines() == ["[ 가", "[ a"])
        #expect(driver.cells[col: 4, row: 0] == Cell.blank)
        #expect(driver.cells[col: 3, row: 1] == Cell.blank)
        #expect(hasNoTornGlyph(driver.cells))
    }
}

@Suite struct ANSIDiffEncoderTests {
    private static let begin = "\u{1B}[?2026h"
    private static let end = "\u{1B}[?2026l"

    /// A buffer showing `rows`. Upper-case letters get `style`.
    private static func buffer(_ rows: [String], style: TUIStyle = .plain) -> CellBuffer {
        let cols = rows.map { GraphemeWidth.width(of: $0) }.max() ?? 0
        var buffer = CellBuffer(size: CellSize(cols: cols, rows: rows.count))
        for (row, text) in rows.enumerated() {
            var col = 0
            for grapheme in text {
                let width = GraphemeWidth.width(of: grapheme)
                let visible = grapheme.isUppercase ? style : TUIStyle.plain
                let point = CellPoint(col: col, row: row)
                buffer.put(grapheme, width: width, at: point, style: visible, clip: buffer.bounds)
                col += width
            }
        }
        return buffer
    }

    @Test func theFirstFrameClearsAndIsWrappedInASynchronizedUpdate() {
        let frame = ANSIDiffEncoder.encode(previous: nil, next: Self.buffer(["hi   ", "     "]))
        #expect(frame.text == Self.begin + "\u{1B}[0m\u{1B}[2J\u{1B}[1;1Hhi" + Self.end)
        #expect(frame.dirtyCells == 2)
    }

    @Test func anUnchangedBufferEncodesToNothing() {
        let buffer = Self.buffer(["same", "rows"])
        #expect(ANSIDiffEncoder.encode(previous: buffer, next: buffer) == .empty)
    }

    @Test func oneChangedCellIsOneMoveAndOneGrapheme() {
        let frame = ANSIDiffEncoder.encode(previous: Self.buffer(["hello"]), next: Self.buffer(["heLlo"]))
        #expect(frame.text == Self.begin + "\u{1B}[1;3HL" + Self.end)
        #expect(frame.dirtyCells == 1)
    }

    @Test func adjacentChangesShareOneMoveAndSeparateRunsGetTheirOwn() {
        let previous = Self.buffer(["abcdefgh", "abcdefgh"])
        let next = Self.buffer(["aXYZefgQ", "Rbcdefgh"])
        let frame = ANSIDiffEncoder.encode(previous: previous, next: next)
        // After the last column the cursor position is not relied on: the next row starts with a move.
        #expect(frame.text == Self.begin + "\u{1B}[1;2HXYZ\u{1B}[1;8HQ\u{1B}[2;1HR" + Self.end)
        #expect(frame.dirtyCells == 5)
    }

    @Test func aStyleIsSelectedOncePerRunAndResetAtTheEnd() {
        let bold = TUIStyle(foreground: .red, attributes: [.bold])
        let frame = ANSIDiffEncoder.encode(previous: Self.buffer(["....."]), next: Self.buffer(["AB..C"], style: bold))
        let expected = "\u{1B}[1;1H\u{1B}[0;1;31mAB\u{1B}[1;5HC\u{1B}[0m"
        #expect(frame.text == Self.begin + expected + Self.end)
    }

    @Test func aWideGraphemeAdvancesTheCursorByTwo() {
        let frame = ANSIDiffEncoder.encode(previous: Self.buffer(["abcd"]), next: Self.buffer(["한xd"]))
        #expect(frame.text == Self.begin + "\u{1B}[1;1H한x" + Self.end)
        #expect(frame.dirtyCells == 3)
    }

    @Test func aSizeChangeRepaintsFromAClearedScreen() {
        let frame = ANSIDiffEncoder.encode(previous: Self.buffer(["ab"]), next: Self.buffer(["ab "]))
        #expect(frame.text == Self.begin + "\u{1B}[0m\u{1B}[2J\u{1B}[1;1Hab" + Self.end)
    }

    @Test func sgrParametersCoverAttributesAndAllColorForms() {
        #expect(ANSIDiffEncoder.sgr(.plain) == "\u{1B}[0m")
        let rich = TUIStyle(
            foreground: .rgb(red: 1, green: 2, blue: 3), background: .indexed(200),
            attributes: [.underline, .dim, .inverse]
        )
        #expect(ANSIDiffEncoder.sgr(rich) == "\u{1B}[0;2;4;7;38;2;1;2;3;48;5;200m")
        let bright = TUIStyle(foreground: .ansi(9), background: .brightBlack)
        #expect(ANSIDiffEncoder.sgr(bright) == "\u{1B}[0;91;100m")
    }

    @Test func aRenderedUpdateTouchesOnlyTheChangedCells() {
        var store = SlotStore()
        let status = store.makeSlot("idle")
        var driver = TestDriver(store: store, cols: 20, rows: 3) {
            VStack {
                Text("Session default")
                SlotScope { reader in Text("status: \(reader[status])") }
                Text("footer")
            }
        }
        let first = driver.render()
        #expect(first.text.hasPrefix(Self.begin + "\u{1B}[0m\u{1B}[2J"))
        #expect(first.text.hasSuffix(Self.end))

        driver.store.set(status, to: "busy")
        driver.render()
        #expect(driver.ansiFrame() == Self.begin + "\u{1B}[2;9Hbusy" + Self.end)
        #expect(driver.counters.dirtyCells == 4)
    }
}

@Suite struct SecureFieldTests {
    @Test func typedTextNeverReachesTheScreenTheDumpOrAFrame() {
        let secret = "Zq9한👍🏽"
        var store = SlotStore()
        let password = store.makeSlot("")
        var driver = TestDriver(store: store, cols: 24, rows: 2) {
            VStack {
                Text("Sign in")
                SecureField("Password", text: password.binding).id("pw")
            }
        }
        var frames = driver.render().text
        driver.handle(event: .key(.tab))
        for grapheme in secret {
            driver.handle(event: .key(.character(grapheme)))
            frames += driver.render().text
            #expect(hasNoTornGlyph(driver.cells))
        }
        #expect(driver.store.value(of: password) == secret)
        #expect(driver.plainLines() == ["Sign in", "•••••"])
        #expect(driver.treeDump().contains("secure-field \"•••••\" #pw"))
        #expect(!driver.treeDump().contains(secret))

        let screen = driver.cells.plainLines(keepTrailingSpaces: true).joined()
        for grapheme in secret {
            #expect(!screen.contains(grapheme), "screen shows \(grapheme)")
            #expect(!driver.treeDump().contains(grapheme), "dump shows \(grapheme)")
        }
        for fragment in ["Z", "q", "한", "👍🏽"] {
            #expect(!frames.contains(fragment), "a frame carries \(fragment)")
        }

        driver.handle(event: .key(.backspace))
        driver.render()
        #expect(driver.plainLines()[1] == "••••")
        #expect(driver.store.value(of: password) == "Zq9한")
    }

    @Test func anEmptySecureFieldShowsItsPlaceholder() {
        var store = SlotStore()
        let password = store.makeSlot("")
        var driver = TestDriver(store: store, cols: 12, rows: 1) {
            SecureField("Password", text: password.binding)
        }
        driver.render()
        #expect(driver.plainLines() == ["Password"])
        #expect(driver.cells[col: 0, row: 0].style.enabled.contains(.dim))
    }
}

@Suite struct StyleTests {
    @Test func consecutiveStyleModifiersMergeIntoOneStyle() {
        let view: StyledView<Text> = Text("a").foreground(.red).bold().underline()
        #expect(view.style == TUIStyle(foreground: .red, attributes: [.bold, .underline]))
        let toggled: StyledView<Text> = Text("a").bold().dim().bold(false)
        #expect(toggled.style.enabled == [.dim])
    }

    @Test func aStyledRowAddsNoNodeAndCarriesTheSharedStyle() {
        var driver = TestDriver(cols: 12, rows: 3) {
            VStack {
                ForEach(0..<3) { index in
                    Text("row \(index)").foreground(.red).bold().underline()
                }
            }
        }
        driver.render()
        #expect(driver.treeDump() == """
            root @0,0 5x3
              vstack @0,0 5x3
                text "row 0" [fg=ansi1 bold underline] @0,0 5x1
                text "row 1" [fg=ansi1 bold underline] @0,1 5x1
                text "row 2" [fg=ansi1 bold underline] @0,2 5x1
            """)
        let shared = TUIStyle(foreground: .red, attributes: [.bold, .underline])
        #expect((0..<3).allSatisfy { driver.cells[col: 0, row: $0].style == shared })
    }

    @Test func stylesAreInheritedAndAnInnerModifierWins() {
        var driver = TestDriver(cols: 6, rows: 2) {
            VStack {
                Text("a")
                Text("b").bold(false).foreground(.blue)
            }
            .foreground(.green)
            .bold()
        }
        driver.render()
        #expect(driver.cells[col: 0, row: 0].style == TUIStyle(foreground: .green, attributes: [.bold]))
        #expect(driver.cells[col: 0, row: 1].style == TUIStyle(foreground: .blue))
    }
}

@Suite struct TreeDumpTests {
    @Test func dumpListsEveryNodeWithItsRectangle() {
        var store = SlotStore()
        let name = store.makeSlot("")
        var driver = TestDriver(store: store, cols: 30, rows: 8) {
            VStack {
                HStack {
                    Text("가나다 hello").bold()
                    Spacer()
                    Text("AGENT")
                }
                Divider()
                TextField("Name", text: name.binding).id("name")
                SlotScope { reader in Text("typed: \(reader[name])") }
                Button("Go") { _ in }.border()
                ViewThatFits {
                    Text("a label that is far too long to fit here")
                    Text("short")
                }
            }
        }
        driver.render()
        #expect(driver.treeDump() == """
            root @0,0 30x8
              vstack @0,0 30x8
                hstack @0,0 30x1
                  text "가나다 hello" [bold] @0,0 12x1
                  spacer @13,0 11x0
                  text "AGENT" @25,0 5x1
                divider horizontal @0,1 30x1
                text-field "" #name @0,2 30x1
                scope @0,3 7x1
                  text "typed: " @0,3 7x1
                border @0,4 8x3
                  button "Go" @1,5 6x1
                view-that-fits @0,7 5x1
                  text "a label that is far too long to fit here" (not placed)
                  text "short" @0,7 5x1
            """)
    }
}
