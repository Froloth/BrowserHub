/// Where an `<img>` of the page is in the viewport, in CSS pixels, when a screenshot was taken.
public struct PageImageRect: Sendable, Equatable, Codable {
    /// The number of the image among the `<img>` elements of at least two by two pixels, in document order.
    public var index: Int
    /// The accessible name of the image: its `aria-label`, `alt` or `title`.
    public var alt: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var viewportWidth: Double
    public var viewportHeight: Double

    public init(
        index: Int, alt: String, x: Double, y: Double, width: Double, height: Double, viewportWidth: Double,
        viewportHeight: Double
    ) {
        self.index = index
        self.alt = alt
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
    }
}
