import ABRemote
import Testing

@Suite("Canvas transform")
struct RemoteCanvasTransformTests {
    private let viewW = 400.0
    private let viewH = 800.0
    private let imageW = 1280.0
    private let imageH = 800.0

    @Test func identityAspectFitsInsidePortraitContainer() throws {
        let rect = try #require(
            RemoteCanvasTransform.identity.contentRect(
                viewWidth: viewW,
                viewHeight: viewH,
                imageWidth: imageW,
                imageHeight: imageH
            )
        )
        #expect(rect.x == 0)
        #expect(rect.width == 400)
        #expect(rect.height == 250)
        #expect(rect.y == 275)

        // Points above or below the letterboxed image return nil.
        #expect(
            RemoteCanvasTransform.identity.normalizedPoint(
                viewX: 200,
                viewY: 274,
                viewWidth: viewW,
                viewHeight: viewH,
                imageWidth: imageW,
                imageHeight: imageH
            ) == nil
        )
        let center = try #require(
            RemoteCanvasTransform.identity.normalizedPoint(
                viewX: 200,
                viewY: 400,
                viewWidth: viewW,
                viewHeight: viewH,
                imageWidth: imageW,
                imageHeight: imageH
            )
        )
        #expect(abs(center.u - 0.5) < 1e-9)
        #expect(abs(center.v - 0.5) < 1e-9)
    }

    @Test func centeredZoomRespectsBoundsAndMapsBackToView() throws {
        let zoomed = RemoteCanvasTransform.identity.centered(
            scale: 2.5,
            viewWidth: viewW,
            viewHeight: viewH,
            imageWidth: imageW,
            imageHeight: imageH
        )
        let rect = try #require(
            zoomed.contentRect(viewWidth: viewW, viewHeight: viewH, imageWidth: imageW, imageHeight: imageH)
        )
        // Base is 400x250 centered at y=275; 2.5x is 1000x625. Height <= 800 so it remains vertically centered.
        #expect(abs(rect.width - 1000) < 1e-9)
        #expect(abs(rect.height - 625) < 1e-9)
        #expect(abs(rect.x - (-300)) < 1e-9)
        #expect(abs(rect.y - 87.5) < 1e-9)

        let point = try #require(NormalizedPoint(u: 0.75, v: 0.4))
        let mapped = try #require(
            zoomed.viewPoint(for: point, viewWidth: viewW, viewHeight: viewH, imageWidth: imageW, imageHeight: imageH)
        )
        let roundTripped = try #require(
            zoomed.normalizedPoint(
                viewX: mapped.x,
                viewY: mapped.y,
                viewWidth: viewW,
                viewHeight: viewH,
                imageWidth: imageW,
                imageHeight: imageH
            )
        )
        #expect(abs(roundTripped.u - point.u) < 1e-9)
        #expect(abs(roundTripped.v - point.v) < 1e-9)
    }

    @Test func pinchZoomKeepsAnchorPixelStationaryWhenWithinPanRange() throws {
        // Anchor near the interior so 4x zoom (1600x1000) stays within [-1200, 0] x [-200, 0] pan bounds.
        let anchorX = 280.0
        let anchorY = 385.0
        let before = try #require(
            RemoteCanvasTransform.identity.normalizedPoint(
                viewX: anchorX,
                viewY: anchorY,
                viewWidth: viewW,
                viewHeight: viewH,
                imageWidth: imageW,
                imageHeight: imageH
            )
        )
        let zoomed = RemoteCanvasTransform.identity.zoomed(
            by: 4.0,
            anchorX: anchorX,
            anchorY: anchorY,
            viewWidth: viewW,
            viewHeight: viewH,
            imageWidth: imageW,
            imageHeight: imageH
        )
        #expect(zoomed.scale == 4.0)
        let after = try #require(
            zoomed.normalizedPoint(
                viewX: anchorX,
                viewY: anchorY,
                viewWidth: viewW,
                viewHeight: viewH,
                imageWidth: imageW,
                imageHeight: imageH
            )
        )
        #expect(abs(after.u - before.u) < 1e-9)
        #expect(abs(after.v - before.v) < 1e-9)

        // Pinning near the top edge clamps rect.y at 0 instead of introducing a dead gap.
        let edgeZoomed = RemoteCanvasTransform.identity.zoomed(
            by: 4.0,
            anchorX: 320,
            anchorY: 340,
            viewWidth: viewW,
            viewHeight: viewH,
            imageWidth: imageW,
            imageHeight: imageH
        )
        let edgeRect = try #require(
            edgeZoomed.contentRect(viewWidth: viewW, viewHeight: viewH, imageWidth: imageW, imageHeight: imageH)
        )
        #expect(abs(edgeRect.y - 0) < 1e-9)
    }

    @Test func panClampsWithinContentEdgesAndResetsAtMinimumScale() throws {
        let zoomed = RemoteCanvasTransform.identity.centered(
            scale: 4.0,
            viewWidth: viewW,
            viewHeight: viewH,
            imageWidth: imageW,
            imageHeight: imageH
        )
        let pannedFar = zoomed.panned(
            deltaX: 5_000,
            deltaY: -5_000,
            viewWidth: viewW,
            viewHeight: viewH,
            imageWidth: imageW,
            imageHeight: imageH
        )
        let rect = try #require(
            pannedFar.contentRect(viewWidth: viewW, viewHeight: viewH, imageWidth: imageW, imageHeight: imageH)
        )
        #expect(abs(rect.x - 0) < 1e-9)
        #expect(abs((rect.y + rect.height) - viewH) < 1e-9)

        let reset = pannedFar.zoomed(
            by: 0.1,
            anchorX: 200,
            anchorY: 400,
            viewWidth: viewW,
            viewHeight: viewH,
            imageWidth: imageW,
            imageHeight: imageH
        )
        #expect(reset.scale == 1.0)
        #expect(reset.offsetX == 0)
        #expect(reset.offsetY == 0)
    }
}
