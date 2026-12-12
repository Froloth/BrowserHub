import ABClient
import ABCore
import ABProtocol
import ABTUI
import Foundation
import TerminalUI

/// The pictures of the reader image slots, read with one inline `page.screenshot` of the viewport: the
/// daemon returns the PNG with the rects of the page's `<img>` elements, and each slot is cropped from it.
/// A screenshot reads the page and is not held back by the lease, so this works while a person has
/// control. A failure never ends the TUI: the slots say why they stay empty.
extension TUISessionController {
    /// Loads the pending slots of the reader, when it shows any, and commits what it found unless the
    /// page changed meanwhile.
    func loadReaderImages() async {
        let start = store.state
        guard start.wantsReaderImages else { return }
        let results = await readImages(for: start.pendingReaderImageSlots)
        guard !Task.isCancelled else { return }
        store.commit { state in
            state.applyReaderImages(
                results, url: start.url, generation: start.generation, epoch: start.readerImageEpoch)
        }
    }

    private func readImages(for slots: [ReaderImageSlotRef]) async -> [Int: ReaderImageLoadState] {
        let params = PageScreenshotParams(session: session, fullPage: false, inline: true)
        let result: PageScreenshotResult
        do {
            result = try await call { connection throws(ABError) in
                try await connection.call(.pageScreenshot, params: params, as: PageScreenshotResult.self)
            }
        } catch {
            return Self.failed(slots, "image unavailable (\(error.code.rawValue))")
        }
        guard let encoded = result.base64, let data = Data(base64Encoded: encoded),
              let screenshot = TerminalUI.PNGDecoder.decodeRGBA([UInt8](data))
        else { return Self.failed(slots, "image unavailable") }
        return ReaderImageCropper.results(for: slots, rects: result.images ?? [], screenshot: screenshot)
    }

    static func failed(_ slots: [ReaderImageSlotRef], _ reason: String) -> [Int: ReaderImageLoadState] {
        Dictionary(slots.map { ($0.index, ReaderImageLoadState.failed(reason)) }) { first, _ in first }
    }
}
