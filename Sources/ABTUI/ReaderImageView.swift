import TerminalUI

/// One image of the reader: a header line and a stage of seven lines, eight lines in every state. The
/// picture loads, shows or fails inside the stage, so the text below the slot never moves.
struct ReaderImageSlotView: View {
    let slot: ReaderImageSlotRef
    let state: ReaderImageLoadState
    let mode: ReaderImageMode
    let graphics: TerminalGraphicsProtocol
    let width: Int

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

    /// `▌ ▣ Diagram · 8-row slot · half-block`.
    private var header: Text {
        Text(TUITheme.gutter).foregroundStyle(TUITheme.accent)
            + Text("\(ReaderLayout.imageMark)\(slot.alt) · \(slot.reservedRows)-row slot · \(statusTag)")
                .foregroundStyle(TUITheme.textSecondary)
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

/// The slot of one reader image, with its picture and the image settings read from the store.
struct ReaderImageSlotRow: View {
    let slot: ReaderImageSlotRef
    let width: Int
    let store: ObservableStore<BrowserTUIState>

    var body: some View {
        ReaderImageSlotView(
            slot: slot, state: store.readerImages[slot.index] ?? .pending, mode: store.imageMode,
            graphics: store.graphics, width: width)
    }
}
