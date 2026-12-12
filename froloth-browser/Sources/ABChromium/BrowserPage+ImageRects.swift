import ABCore

/// The `<img>` rects an inline screenshot carries, so a terminal reader can crop each picture from it.
extension BrowserPage {
    /// Reads `getBoundingClientRect` of every `<img>` of at least two by two pixels and changes nothing.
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
    /// The longest the rects may take; a page that cannot answer in time gets its screenshot without them.
    static let imageRectsBudget = Duration.seconds(2)

    /// The rects of the images of the page, or nil when there are none or the page could not say. Never
    /// throws: a screenshot does not fail because its rects are missing.
    func imageRects(before deadline: ContinuousClock.Instant) async -> [PageImageRect]? {
        let limit = min(deadline, clock.now + Self.imageRectsBudget)
        guard let response = try? await sendWithDeadline(limit, what: "image rects", operation: { [self] in
            try await self.send(
                "Runtime.evaluate",
                params: ["expression": .string(Self.imageRectsScript), "returnByValue": true],
                sessionID: self.mainSessionID)
        }), response["exceptionDetails"] == nil
        else { return nil }
        return Self.imageRects(from: Self.extractEvalValue(from: response["result"]))
    }

    /// The rects in a script result. Nil for an empty list or a value of another shape.
    static func imageRects(from value: JSONValue) -> [PageImageRect]? {
        guard let rects = try? value.decode([PageImageRect].self), !rects.isEmpty else { return nil }
        return rects
    }
}
