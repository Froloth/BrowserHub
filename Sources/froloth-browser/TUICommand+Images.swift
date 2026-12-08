import ABClient
import ABCore
import ABProtocol
import ABTUI
import Foundation
import TerminalUI

/// The pictures of the reader image slots, read with the RPCs that exist: `page.eval` for where the
/// `<img>` elements are in the viewport, and one `page.screenshot` of the viewport to crop them from.
/// Neither changes the page. A failure never ends the TUI: the slots say why they stay empty.
extension TUISessionController {
    /// Where every `<img>` of at least two by two pixels is, in document order, in viewport CSS pixels.
    static let imageRectsScript = """
        (() => {
          const vw = window.innerWidth, vh = window.innerHeight;
          return Array.from(document.images)
            .map((img) => ({ img, r: img.getBoundingClientRect() }))
            .filter(({ r }) => r.width >= 2 && r.height >= 2)
            .map(({ img, r }, index) => ({
              index,
              alt: (img.getAttribute('aria-label') || img.alt || img.title || '').trim(),
              x: r.left, y: r.top, width: r.width, height: r.height,
              viewportWidth: vw, viewportHeight: vh
            }));
        })()
        """
    /// How long `page.eval` may take before the slots give up.
    static let imageRectsTimeoutMs = 1500
    static let heldControlReason = "page.eval waits while you hold control · h hands back"

    /// Loads the pending slots of the reader, when it shows any, and commits what it found unless the
    /// page changed meanwhile.
    func loadReaderImages() async {
        let start = store.state
        guard start.wantsReaderImages else { return }
        let slots = start.pendingReaderImageSlots
        // The daemon holds `page.eval` back while a person has the lease; waiting would stall every key.
        let results = start.lease.state == .humanControl
            ? Self.failed(slots, Self.heldControlReason)
            : await readImages(for: slots)
        guard !Task.isCancelled else { return }
        store.commit { state in
            state.applyReaderImages(
                results, url: start.url, generation: start.generation, epoch: start.readerImageEpoch)
        }
    }

    private func readImages(for slots: [ReaderImageSlotRef]) async -> [Int: ReaderImageLoadState] {
        let eval = PageEvalParams(
            session: session, expression: Self.imageRectsScript, timeoutMs: Self.imageRectsTimeoutMs)
        let shot = PageScreenshotParams(session: session, fullPage: false, inline: true)
        do {
            let rects = try await call { connection throws(ABError) in
                Self.rects(from: try await connection.call(.pageEval, params: eval, as: PageEvalResult.self).value)
            }
            guard rects.contains(where: Self.isInViewport) else {
                return ReaderImageCropper.results(for: slots, rects: rects, screenshot: nil)
            }
            let result = try await call { connection throws(ABError) in
                try await connection.call(.pageScreenshot, params: shot, as: PageScreenshotResult.self)
            }
            guard let encoded = result.base64, let data = Data(base64Encoded: encoded),
                  let screenshot = TerminalUI.PNGDecoder.decodeRGBA([UInt8](data))
            else { return Self.failed(slots, "image unavailable") }
            return ReaderImageCropper.results(for: slots, rects: rects, screenshot: screenshot)
        } catch {
            return Self.failed(slots, "image unavailable (\(error.code.rawValue))")
        }
    }

    /// The rects in the answer of `page.eval`. None when the answer has another shape.
    static func rects(from value: JSONValue) -> [DOMImageRect] {
        guard let data = try? JSONEncoder().encode(value) else { return [] }
        return (try? JSONDecoder().decode([DOMImageRect].self, from: data)) ?? []
    }

    static func isInViewport(_ rect: DOMImageRect) -> Bool {
        rect.x < rect.viewportWidth && rect.x + rect.width > 0 && rect.y < rect.viewportHeight
            && rect.y + rect.height > 0
    }

    static func failed(_ slots: [ReaderImageSlotRef], _ reason: String) -> [Int: ReaderImageLoadState] {
        Dictionary(slots.map { ($0.index, ReaderImageLoadState.failed(reason)) }) { first, _ in first }
    }
}
