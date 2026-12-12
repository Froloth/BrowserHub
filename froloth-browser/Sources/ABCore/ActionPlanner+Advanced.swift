/// Hover, select, drag and scroll: the pointer and selection actions beyond click, fill, type and press.

/// A point of the viewport in CSS pixels.
public struct ViewportPoint: Sendable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// A checked wheel turn: over a target, at a viewport point, or at the centre of the viewport.
public struct ScrollRequest: Sendable, Equatable {
    /// The vertical distance of a scroll that names no distance, in CSS pixels.
    public static let defaultDeltaY = 400.0

    public var target: ActionTarget?
    /// Where the wheel turns when there is no target. Nil is the centre of the viewport.
    public var point: ViewportPoint?
    public var deltaX: Double
    /// Positive scrolls toward the end of the page.
    public var deltaY: Double

    /// Checks the numbers and fills in the default distance: 400 pixels down when neither delta is given.
    public init(
        target: ActionTarget? = nil,
        x: Double? = nil,
        y: Double? = nil,
        deltaX: Double? = nil,
        deltaY: Double? = nil
    ) throws(ABError) {
        for (name, value) in [("x", x), ("y", y), ("deltaX", deltaX), ("deltaY", deltaY)] {
            if let value, !value.isFinite {
                throw ABError(.invalidArguments, "scroll needs a finite \(name)")
            }
        }
        if target != nil, x != nil || y != nil {
            throw ABError(
                .invalidArguments, "scroll takes a target or a point, not both",
                hint: "pass a target, or x and y, or neither to scroll at the centre of the viewport")
        }
        self.target = target
        switch (x, y) {
        case let (x?, y?): point = ViewportPoint(x: x, y: y)
        case (nil, nil): point = nil
        default: throw ABError(.invalidArguments, "scroll needs both x and y, or neither")
        }
        let hasDistance = deltaX != nil || deltaY != nil
        self.deltaX = deltaX ?? 0
        self.deltaY = deltaY ?? (hasDistance ? 0 : Self.defaultDeltaY)
    }
}

extension ActionPlanner {
    /// A selection needs at least one option value or label.
    public static func validateSelection(_ values: [String]) throws(ABError) {
        guard !values.isEmpty else {
            throw ABError(
                .invalidArguments, "select needs at least one value",
                hint: "pass an option value or label")
        }
    }

    static func hoverSteps(_ target: ActionTarget, _ expectedGeneration: Int?) -> [ActionStep] {
        [
            .resolve(target, expectedGeneration: expectedGeneration),
            .scrollIntoView,
            .requireActionable(.clickable),
            .mouseMove,
            .settle
        ]
    }

    static func selectSteps(_ target: ActionTarget, _ values: [String], _ expectedGeneration: Int?) -> [ActionStep] {
        [
            .resolve(target, expectedGeneration: expectedGeneration),
            .scrollIntoView,
            .requireActionable(.editable),
            .selectOptions(values),
            .settle
        ]
    }

    static func dragSteps(
        from source: ActionTarget, to destination: ActionTarget, _ expectedGeneration: Int?
    ) -> [ActionStep] {
        [
            .resolve(source, expectedGeneration: expectedGeneration),
            .scrollIntoView,
            .requireActionable(.clickable),
            .resolveDestination(destination, expectedGeneration: expectedGeneration),
            .requireDestinationActionable,
            .mouseDrag,
            .settle
        ]
    }

    /// With a target the wheel turns over it; the executor reads the point from the prepared target.
    static func scrollSteps(_ request: ScrollRequest, _ expectedGeneration: Int?) -> [ActionStep] {
        let wheel = ActionStep.mouseWheel(at: request.point, deltaX: request.deltaX, deltaY: request.deltaY)
        guard let target = request.target else { return [wheel, .settle] }
        return [
            .resolve(target, expectedGeneration: expectedGeneration),
            .scrollIntoView,
            .requireActionable(.clickable),
            wheel,
            .settle
        ]
    }
}
