import TerminalUI

/// One image of the reader: a header line and a stage of seven lines, eight lines in every state. The
/// picture loads, shows or fails inside the stage, so the text below the slot never moves. A linked image
/// shows the ref of its link in the header, which turns amber while the link has focus.
struct ReaderImageSlotView: View {
    let slot: ReaderImageSlotRef
    let state: ReaderImageLoadState
    let mode: ReaderImageMode
    let graphics: TerminalGraphicsProtocol
    let width: Int
    var refs: [Int] = []
    var isFocused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: 1, alignment: .topLeading)
            stage
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: ReaderImageSlot.stageRows, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: ReaderImageSlot.reservedRows, alignment: .topLeading)
    }

    /// `▌ ▣ Diagram · 8-row slot · half-block`; a linked image `▌ ▣ Diagram [e54] · 8-row slot · …`, and
    /// `▌ ▸ ▣ Diagram [e54] · …` in bold amber while it has focus.
    private var header: Text {
        let gutter = Text(TUITheme.gutter).foregroundStyle(TUITheme.accent)
        let marks = refs.map { " [e\($0)]" }.joined()
        let tail = " · \(slot.reservedRows)-row slot · \(statusTag)"
        guard !isFocused else {
            return gutter
                + Text("▸ \(ReaderLayout.imageMark)\(slot.alt)\(marks)\(tail)").bold().foregroundStyle(TUITheme.accent)
        }
        return gutter
            + Text("\(ReaderLayout.imageMark)\(slot.alt)").foregroundStyle(TUITheme.textSecondary)
            + Text(marks).dim().foregroundStyle(TUITheme.textSecondary)
            + Text(tail).foregroundStyle(TUITheme.textSecondary)
    }

    /// What the stage shows, as one word in the header.
    var statusTag: String {
        switch state {
        case .pending: "loading"
        case .failed: "failed"
        case .ready: usesKitty ? "kitty" : "half-block"
        }
    }

    /// Kitty images only where the terminal draws them and the person did not ask for half blocks.
    var usesKitty: Bool {
        mode == .auto && graphics == .kitty
    }

    /// The cells the picture takes: the reading measure wide at most, the stage high at most.
    static func cellSize(of asset: ReaderImageAsset, width: Int) -> TerminalSize {
        let available = TerminalSize(
            width: min(ReaderDocument.measure(for: width), max(8, width - 4)), height: ReaderImageSlot.stageRows)
        return PixelGeometry.fit(
            pixelSize: TerminalSize(width: asset.pixelWidth, height: asset.pixelHeight), in: available)
    }

    @ViewBuilder
    private var stage: some View {
        switch state {
        case .pending:
            Text("  ◌ loading image… (\(slot.reservedRows)-row fixed slot)").foregroundStyle(TUITheme.textSecondary)
        case .failed(let reason):
            Text("  △ \(TUIText.sanitized(reason)) · alt: \(slot.alt)").foregroundStyle(TUITheme.warning)
        case .ready(let asset):
            HStack(alignment: .top, spacing: 0) {
                Text("  ")
                picture(asset)
            }
        }
    }

    @ViewBuilder
    private func picture(_ asset: ReaderImageAsset) -> some View {
        let cells = Self.cellSize(of: asset, width: width)
        if usesKitty {
            KittyImage(asset.kitty, cellSize: cells)
        } else {
            HalfBlockImage(asset.rgba, cellSize: cells)
        }
    }
}

/// The slot of one reader image, with its picture and the image settings read from the store. The slot of
/// a linked image takes focus on a click and follows the link on a second one, as a link line does.
struct ReaderImageSlotRow: View {
    let slot: ReaderImageSlotRef
    let refs: [Int]
    let width: Int
    let store: ObservableStore<BrowserTUIState>
    let input: TUIInput

    var body: some View {
        let actions = input
        let first = refs.first
        let focused = ReaderLines.number(of: store.focusedRowID)
        return ReaderImageSlotView(
            slot: slot, state: store.readerImages[slot.index] ?? .pending, mode: store.imageMode,
            graphics: store.graphics, width: width, refs: refs, isFocused: focused.map(refs.contains) ?? false)
            .onMouseEvent { event, _ in
                guard event.kind == .down, event.button == .left, let first else { return false }
                actions.point(atRow: "@e\(first)")
                return true
            }
    }
}
