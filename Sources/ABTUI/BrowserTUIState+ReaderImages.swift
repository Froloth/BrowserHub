/// `I`, `:images`, and the pictures of the reader image slots, as pure state changes.
extension BrowserTUIState {
    /// The image slots of the reader document, in document order.
    public var readerImageSlots: [ReaderImageSlotRef] {
        reader.blocks.compactMap(\.imageSlot)
    }

    /// The slots whose picture is still to be loaded.
    public var pendingReaderImageSlots: [ReaderImageSlotRef] {
        readerImageSlots.filter { readerImages[$0.index] == .pending }
    }

    /// True when the reader shows image slots that wait for their picture.
    public var wantsReaderImages: Bool {
        mode == .reader && imageMode != .off && !pendingReaderImageSlots.isEmpty
    }

    /// Marks the images of the document without a picture as pending, so their slots show at once at
    /// their full height, and forgets the pictures of images the document no longer has.
    mutating func markPendingReaderImages() {
        let indices = Set(readerImageSlots.map(\.index))
        readerImages = readerImages.filter { indices.contains($0.key) }
        guard imageMode != .off else { return }
        for index in indices where readerImages[index] == nil {
            readerImages[index] = .pending
        }
    }

    /// `I`: inline images on (`auto`) or off.
    public mutating func toggleImageMode() -> [BrowserTUIIntent] {
        setImageMode(imageMode == .off ? .auto : .off)
    }

    /// `:images auto|half-block|off`. Turning images on asks the daemon side for the pictures, and tries
    /// again those that failed.
    public mutating func setImageMode(_ next: ReaderImageMode) -> [BrowserTUIIntent] {
        imageMode = next
        relayoutReader()
        status = "inline images: \(next.rawValue)"
        guard next != .off else { return [] }
        readerImages = readerImages.filter { _, state in
            if case .failed = state { return false }
            return true
        }
        markPendingReaderImages()
        return [.loadReaderImages]
    }

    /// Takes the pictures loaded for the page at `url` and `generation`. Only pending slots change, and
    /// nothing changes when another page or another version of it is shown by now. False when stale.
    @discardableResult
    public mutating func applyReaderImages(
        _ results: [Int: ReaderImageLoadState], url startURL: String, generation startGeneration: Int, epoch: Int
    ) -> Bool {
        guard url == startURL, generation == startGeneration, readerImageEpoch == epoch else { return false }
        for (index, result) in results where readerImages[index] == .pending {
            readerImages[index] = result
        }
        return true
    }
}
