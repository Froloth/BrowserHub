/// Aspect-fit zoom and pan state mapping between phone view points and normalized remote viewport coordinates.
public struct RemoteCanvasTransform: Sendable, Equatable {
    public static let identity = Self()
    public static let scaleRange: ClosedRange<Double> = 1.0...4.0

    public var scale: Double
    public var offsetX: Double
    public var offsetY: Double

    public init(scale: Double = 1.0, offsetX: Double = 0, offsetY: Double = 0) {
        let validScale = scale.isFinite ? min(max(scale, Self.scaleRange.lowerBound), Self.scaleRange.upperBound) : 1.0
        self.scale = validScale
        self.offsetX = offsetX.isFinite ? offsetX : 0
        self.offsetY = offsetY.isFinite ? offsetY : 0
    }

    /// Returns the rendered image rectangle in view coordinates after applying aspect-fit, zoom, and clamped pan.
    public func contentRect(
        viewWidth: Double,
        viewHeight: Double,
        imageWidth: Double,
        imageHeight: Double
    ) -> (x: Double, y: Double, width: Double, height: Double)? {
        guard let base = Self.baseSize(
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            imageWidth: imageWidth,
            imageHeight: imageHeight
        ) else {
            return nil
        }
        let width = base.width * scale
        let height = base.height * scale
        let originX = Self.clampOrigin(centered: (viewWidth - width) / 2, raw: (viewWidth - width) / 2 + offsetX,
                                       content: width, container: viewWidth)
        let originY = Self.clampOrigin(centered: (viewHeight - height) / 2, raw: (viewHeight - height) / 2 + offsetY,
                                       content: height, container: viewHeight)
        return (x: originX, y: originY, width: width, height: height)
    }

    /// Converts a view-space touch point into normalized `0...1` coordinates inside the rendered page image.
    public func normalizedPoint(
        viewX: Double,
        viewY: Double,
        viewWidth: Double,
        viewHeight: Double,
        imageWidth: Double,
        imageHeight: Double
    ) -> NormalizedPoint? {
        guard viewX.isFinite, viewY.isFinite,
              let rect = contentRect(
                  viewWidth: viewWidth,
                  viewHeight: viewHeight,
                  imageWidth: imageWidth,
                  imageHeight: imageHeight
              )
        else {
            return nil
        }
        guard viewX >= rect.x, viewX <= rect.x + rect.width,
              viewY >= rect.y, viewY <= rect.y + rect.height
        else {
            return nil
        }
        return NormalizedPoint(u: (viewX - rect.x) / rect.width, v: (viewY - rect.y) / rect.height)
    }

    /// Converts a normalized `0...1` coordinate back into view coordinates for touch/drag indicators.
    public func viewPoint(
        for point: NormalizedPoint,
        viewWidth: Double,
        viewHeight: Double,
        imageWidth: Double,
        imageHeight: Double
    ) -> (x: Double, y: Double)? {
        guard let rect = contentRect(
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            imageWidth: imageWidth,
            imageHeight: imageHeight
        ) else {
            return nil
        }
        return (x: rect.x + point.u * rect.width, y: rect.y + point.v * rect.height)
    }

    /// Returns a zoomed transform keeping the content coordinate under `(anchorX, anchorY)` pinned.
    public func zoomed(
        by factor: Double,
        anchorX: Double,
        anchorY: Double,
        viewWidth: Double,
        viewHeight: Double,
        imageWidth: Double,
        imageHeight: Double
    ) -> Self {
        guard factor.isFinite, factor > 0, anchorX.isFinite, anchorY.isFinite,
              let base = Self.baseSize(
                  viewWidth: viewWidth,
                  viewHeight: viewHeight,
                  imageWidth: imageWidth,
                  imageHeight: imageHeight
              ),
              let currentRect = contentRect(
                  viewWidth: viewWidth,
                  viewHeight: viewHeight,
                  imageWidth: imageWidth,
                  imageHeight: imageHeight
              )
        else {
            return self
        }
        let uFraction = (anchorX - currentRect.x) / currentRect.width
        let vFraction = (anchorY - currentRect.y) / currentRect.height
        let nextScale = min(max(scale * factor, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
        let nextWidth = base.width * nextScale
        let nextHeight = base.height * nextScale
        let nextOffsetX = (anchorX - uFraction * nextWidth) - (viewWidth - nextWidth) / 2
        let nextOffsetY = (anchorY - vFraction * nextHeight) - (viewHeight - nextHeight) / 2
        return Self(scale: nextScale, offsetX: nextOffsetX, offsetY: nextOffsetY).clamped(
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            baseWidth: base.width,
            baseHeight: base.height
        )
    }

    /// Translates the zoomed canvas by `(deltaX, deltaY)` while clamping within the view bounds.
    public func panned(
        deltaX: Double,
        deltaY: Double,
        viewWidth: Double,
        viewHeight: Double,
        imageWidth: Double,
        imageHeight: Double
    ) -> Self {
        guard deltaX.isFinite, deltaY.isFinite,
              let base = Self.baseSize(
                  viewWidth: viewWidth,
                  viewHeight: viewHeight,
                  imageWidth: imageWidth,
                  imageHeight: imageHeight
              )
        else {
            return self
        }
        return Self(scale: scale, offsetX: offsetX + deltaX, offsetY: offsetY + deltaY).clamped(
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            baseWidth: base.width,
            baseHeight: base.height
        )
    }

    /// Sets `scale` centered with zero offset (clamped cleanly to valid bounds).
    public func centered(
        scale targetScale: Double,
        viewWidth: Double,
        viewHeight: Double,
        imageWidth: Double,
        imageHeight: Double
    ) -> Self {
        guard targetScale.isFinite,
              let base = Self.baseSize(
                  viewWidth: viewWidth,
                  viewHeight: viewHeight,
                  imageWidth: imageWidth,
                  imageHeight: imageHeight
              )
        else {
            return self
        }
        return Self(scale: targetScale, offsetX: 0, offsetY: 0).clamped(
            viewWidth: viewWidth,
            viewHeight: viewHeight,
            baseWidth: base.width,
            baseHeight: base.height
        )
    }

    private func clamped(viewWidth: Double, viewHeight: Double, baseWidth: Double, baseHeight: Double) -> Self {
        let width = baseWidth * scale
        let height = baseHeight * scale
        let centeredX = (viewWidth - width) / 2
        let centeredY = (viewHeight - height) / 2
        let clampedX = Self.clampOrigin(centered: centeredX, raw: centeredX + offsetX, content: width, container: viewWidth)
        let clampedY = Self.clampOrigin(centered: centeredY, raw: centeredY + offsetY, content: height, container: viewHeight)
        return Self(scale: scale, offsetX: clampedX - centeredX, offsetY: clampedY - centeredY)
    }

    private static func baseSize(
        viewWidth: Double,
        viewHeight: Double,
        imageWidth: Double,
        imageHeight: Double
    ) -> (width: Double, height: Double)? {
        guard viewWidth.isFinite, viewHeight.isFinite, imageWidth.isFinite, imageHeight.isFinite,
              viewWidth > 0, viewHeight > 0, imageWidth > 0, imageHeight > 0
        else {
            return nil
        }
        let fit = min(viewWidth / imageWidth, viewHeight / imageHeight)
        return (width: imageWidth * fit, height: imageHeight * fit)
    }

    private static func clampOrigin(centered: Double, raw: Double, content: Double, container: Double) -> Double {
        guard content > container else { return centered }
        return min(max(raw, container - content), 0)
    }
}
