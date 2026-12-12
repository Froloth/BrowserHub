/// Pure plan steps and query/wait specifications executed by the browser engine boundary.
public enum ActionabilityRequirement: Sendable, Equatable {
    case clickable
    case editable
    case focusable
}

public enum ActionStep: Sendable, Equatable {
    case resolve(ActionTarget, expectedGeneration: Int?)
    case requireActionable(ActionabilityRequirement)
    case scrollIntoView
    case mouseClick(button: MouseButton, count: Int)
    case clearAndFill(String)
    case typeText(String)
    case dispatchKey(KeyPress)
    case settle
    /// Moves the pointer onto the resolved target without pressing a button.
    case mouseMove
    /// Selects the options of the resolved `<select>` that match these values or labels.
    case selectOptions([String])
    /// Names the element a drag ends on.
    case resolveDestination(ActionTarget, expectedGeneration: Int?)
    /// Brings the drag destination into view and checks that the pointer can reach it.
    case requireDestinationActionable
    /// Presses on the resolved target, moves to the destination and releases there.
    case mouseDrag
    /// Turns the wheel over the resolved target, at `point`, or at the centre of the viewport.
    case mouseWheel(at: ViewportPoint?, deltaX: Double, deltaY: Double)
}

public struct ClickOptions: Sendable, Equatable {
    public var button: MouseButton
    public var doubleClick: Bool

    public init(button: MouseButton = .left, doubleClick: Bool = false) {
        self.button = button
        self.doubleClick = doubleClick
    }
}

public enum ActionCommand: Sendable, Equatable {
    case click(target: ActionTarget, options: ClickOptions, expectedGeneration: Int?)
    case fill(target: ActionTarget, value: String, expectedGeneration: Int?)
    case type(target: ActionTarget, text: String, expectedGeneration: Int?)
    case press(key: KeyPress, target: ActionTarget?, expectedGeneration: Int?)
    case hover(target: ActionTarget, expectedGeneration: Int?)
    case select(target: ActionTarget, values: [String], expectedGeneration: Int?)
    case drag(source: ActionTarget, destination: ActionTarget, expectedGeneration: Int?)
    case scroll(ScrollRequest, expectedGeneration: Int?)
}

public enum ActionPlanner {
    public static func plan(_ command: ActionCommand) -> [ActionStep] {
        switch command {
        case let .click(target, options, expectedGeneration):
            [
                .resolve(target, expectedGeneration: expectedGeneration),
                .scrollIntoView,
                .requireActionable(.clickable),
                .mouseClick(button: options.button, count: options.doubleClick ? 2 : 1),
                .settle
            ]
        case let .fill(target, value, expectedGeneration):
            [
                .resolve(target, expectedGeneration: expectedGeneration),
                .scrollIntoView,
                .requireActionable(.editable),
                .clearAndFill(value),
                .settle
            ]
        case let .type(target, text, expectedGeneration):
            [
                .resolve(target, expectedGeneration: expectedGeneration),
                .scrollIntoView,
                .requireActionable(.focusable),
                .typeText(text),
                .settle
            ]
        case let .press(key, target, expectedGeneration):
            if let target {
                [
                    .resolve(target, expectedGeneration: expectedGeneration),
                    .scrollIntoView,
                    .requireActionable(.focusable),
                    .dispatchKey(key),
                    .settle
                ]
            } else {
                [
                    .dispatchKey(key),
                    .settle
                ]
            }
        case let .hover(target, expectedGeneration):
            hoverSteps(target, expectedGeneration)
        case let .select(target, values, expectedGeneration):
            selectSteps(target, values, expectedGeneration)
        case let .drag(source, destination, expectedGeneration):
            dragSteps(from: source, to: destination, expectedGeneration)
        case let .scroll(request, expectedGeneration):
            scrollSteps(request, expectedGeneration)
        }
    }
}

public enum TargetWaitState: String, Sendable, Codable, CaseIterable {
    case visible
    case attached
    case hidden
    case detached
}

/// Where a page script runs. Scripts run in the isolated world by default: they see the DOM but not the page's
/// own JavaScript, and leave nothing the page can observe. The main world is an explicit opt-in that pages can
/// detect, because the script shares globals and prototypes with them.
public enum ScriptWorld: String, Sendable, Equatable, Codable, CaseIterable {
    case isolated
    case main
}

public struct WaitSpec: Sendable, Equatable, Codable {
    public var target: ActionTarget?
    public var state: TargetWaitState
    public var text: String?
    public var urlSubstring: String?
    public var loadComplete: Bool
    public var predicateJS: String?
    /// Where `predicateJS` runs. Nil means the isolated world.
    public var predicateWorld: ScriptWorld?

    public init(
        target: ActionTarget? = nil,
        state: TargetWaitState = .visible,
        text: String? = nil,
        urlSubstring: String? = nil,
        loadComplete: Bool = false,
        predicateJS: String? = nil,
        predicateWorld: ScriptWorld? = nil
    ) {
        self.target = target
        self.state = state
        self.text = text
        self.urlSubstring = urlSubstring
        self.loadComplete = loadComplete
        self.predicateJS = predicateJS
        self.predicateWorld = predicateWorld
    }

    @discardableResult
    public func validated() throws(ABError) -> Self {
        let hasCondition =
            target != nil || text != nil || urlSubstring != nil || loadComplete || predicateJS != nil
        guard hasCondition else {
            throw ABError(
                .invalidArguments,
                "wait needs at least one condition",
                hint: "pass a target, --text, --url, --load, or --fn"
            )
        }
        return self
    }
}

public enum PageProperty: String, Sendable, Codable, CaseIterable {
    case url
    case title
    case text
    case value
    case html
    case attr
    case count

    public func validate(target: ActionTarget?, attribute: String?) throws(ABError) {
        switch self {
        case .url, .title:
            if target != nil {
                throw ABError(.invalidArguments, "getting \(rawValue) does not take a target")
            }
            try rejectAttribute(attribute)
        case .text, .value, .html:
            if target == nil {
                throw ABError(.invalidArguments, "getting \(rawValue) requires a target")
            }
            try rejectAttribute(attribute)
        case .attr:
            if target == nil {
                throw ABError(.invalidArguments, "getting attr requires a target")
            }
            guard let attribute, !attribute.allSatisfy(\.isWhitespace) else {
                throw ABError(.invalidArguments, "getting attr requires an attribute name")
            }
        case .count:
            try Self.validateCountTarget(target)
            try rejectAttribute(attribute)
        }
    }

    private func rejectAttribute(_ attribute: String?) throws(ABError) {
        if attribute != nil {
            throw ABError(.invalidArguments, "getting \(rawValue) does not take an attribute")
        }
    }

    private static func validateCountTarget(_ target: ActionTarget?) throws(ABError) {
        guard let target else {
            throw ABError(.invalidArguments, "getting count requires a css=, text=, or role= target")
        }
        if case .elementRef = target {
            throw ABError(
                .invalidArguments,
                "getting count requires a css=, text=, or role= selector, not a ref",
                details: ["target": .string(target.description)]
            )
        }
    }
}
