public import ABCore

/// What each human action needs, what it may carry, and the ranges of its numbers.
extension HumanInputParams {
    /// Checks that the action has what it needs and nothing that belongs to another action.
    @discardableResult
    public func validated() throws(ABError) -> Self {
        let required = requiredFields
        let present = presentFields
        if let missing = required.subtracting(present).min() {
            throw ABError(.invalidArguments, "the human action \(action.rawValue) requires \(missing)")
        }
        // Every action may name the tab it runs in.
        let allowed = required.union(optionalFields).union(["tab"])
        if let surplus = present.subtracting(allowed).min() {
            throw ABError(.invalidArguments, "the human action \(action.rawValue) takes no \(surplus)")
        }
        try validateCoordinates()
        try validateSelectionAndClicks()
        return self
    }

    /// The pointer actions whose point must lie inside the viewport quadrant.
    private static let viewportPointActions: Set<HumanAction> = [
        .mouseClick, .mouseMove, .mouseDrag, .mouseDown, .mouseDragMove, .mouseUp
    ]

    /// A click, a move and a drag need finite points of 0 or more; a wheel turn needs finite numbers.
    private func validateCoordinates() throws(ABError) {
        let fields = [("x", x), ("y", y), ("deltaY", deltaY), ("toX", toX), ("toY", toY)]
        for (name, value) in fields {
            guard let value else { continue }
            guard value.isFinite else {
                throw ABError(.invalidArguments, "the human action \(action.rawValue) needs a finite \(name)")
            }
            if Self.viewportPointActions.contains(action), value < 0 {
                throw ABError(.invalidArguments, "the human action \(action.rawValue) needs \(name) of 0 or more")
            }
        }
    }

    private func validateSelectionAndClicks() throws(ABError) {
        if let values, values.isEmpty {
            throw ABError(.invalidArguments, "the human action \(action.rawValue) needs at least one value")
        }
        if let clickCount, !(1...2).contains(clickCount) {
            throw ABError(.invalidArguments, "the human action \(action.rawValue) needs a clickCount of 1 or 2")
        }
    }

    private var requiredFields: Set<String> {
        switch action {
        case .click: ["target"]
        case .fill, .type: ["target", "text"]
        case .press: ["key"]
        case .navigate: ["url"]
        case .back, .forward, .reload, .tabNew, .tabClose: []
        case .tabSwitch: ["tab"]
        case .select: ["target", "values"]
        case .insertText: ["text"]
        case .mouseClick, .mouseScroll, .mouseMove, .mouseDrag, .mouseDown, .mouseDragMove, .mouseUp:
            requiredPointerFields
        }
    }

    private var requiredPointerFields: Set<String> {
        switch action {
        case .mouseScroll: ["x", "y", "deltaY"]
        case .mouseDrag: ["x", "y", "toX", "toY"]
        default: ["x", "y"]
        }
    }

    /// `press` may name a target to focus first, `mouseClick` a button and a click count, and `tabNew`
    /// the URL the tab opens on.
    private var optionalFields: Set<String> {
        switch action {
        case .press: ["target"]
        case .tabNew: ["url"]
        case .mouseClick: ["button", "clickCount"]
        default: []
        }
    }

    private var presentFields: Set<String> {
        let fields: [(String, Bool)] = [
            ("target", target != nil), ("text", text != nil), ("key", key != nil), ("url", url != nil),
            ("tab", tab != nil), ("x", x != nil), ("y", y != nil), ("deltaY", deltaY != nil),
            ("values", values != nil), ("button", button != nil), ("clickCount", clickCount != nil),
            ("toX", toX != nil), ("toY", toY != nil)
        ]
        return Set(fields.filter(\.1).map(\.0))
    }
}
