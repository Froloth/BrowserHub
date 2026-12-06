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
}

public enum ActionCommand: Sendable, Equatable {
    case click(target: ActionTarget, button: MouseButton, doubleClick: Bool, expectedGeneration: Int?)
    case fill(target: ActionTarget, value: String, expectedGeneration: Int?)
    case type(target: ActionTarget, text: String, expectedGeneration: Int?)
    case press(key: KeyPress, target: ActionTarget?, expectedGeneration: Int?)
}

public enum ActionPlanner {
    public static func plan(_ command: ActionCommand) -> [ActionStep] {
        switch command {
        case .click(let target, let button, let doubleClick, let expectedGeneration):
            [
                .resolve(target, expectedGeneration: expectedGeneration),
                .scrollIntoView,
                .requireActionable(.clickable),
                .mouseClick(button: button, count: doubleClick ? 2 : 1),
                .settle,
            ]
        case .fill(let target, let value, let expectedGeneration):
            [
                .resolve(target, expectedGeneration: expectedGeneration),
                .scrollIntoView,
                .requireActionable(.editable),
                .clearAndFill(value),
                .settle,
            ]
        case .type(let target, let text, let expectedGeneration):
            [
                .resolve(target, expectedGeneration: expectedGeneration),
                .scrollIntoView,
                .requireActionable(.focusable),
                .typeText(text),
                .settle,
            ]
        case .press(let key, let target, let expectedGeneration):
            if let target {
                [
                    .resolve(target, expectedGeneration: expectedGeneration),
                    .scrollIntoView,
                    .requireActionable(.focusable),
                    .dispatchKey(key),
                    .settle,
                ]
            } else {
                [
                    .dispatchKey(key),
                    .settle,
                ]
            }
        }
    }
}

public enum TargetWaitState: String, Sendable, Codable, CaseIterable {
    case visible
    case attached
    case hidden
    case detached
}

public struct WaitSpec: Sendable, Equatable, Codable {
    public var target: ActionTarget?
    public var state: TargetWaitState
    public var text: String?
    public var urlSubstring: String?
    public var loadComplete: Bool
    public var predicateJS: String?

    public init(
        target: ActionTarget? = nil,
        state: TargetWaitState = .visible,
        text: String? = nil,
        urlSubstring: String? = nil,
        loadComplete: Bool = false,
        predicateJS: String? = nil
    ) {
        self.target = target
        self.state = state
        self.text = text
        self.urlSubstring = urlSubstring
        self.loadComplete = loadComplete
        self.predicateJS = predicateJS
    }

    @discardableResult
    public func validated() throws(ABError) -> WaitSpec {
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
            if attribute != nil {
                throw ABError(.invalidArguments, "getting \(rawValue) does not take an attribute")
            }
        case .text, .value, .html:
            if target == nil {
                throw ABError(.invalidArguments, "getting \(rawValue) requires a target")
            }
            if attribute != nil {
                throw ABError(.invalidArguments, "getting \(rawValue) does not take an attribute")
            }
        case .attr:
            if target == nil {
                throw ABError(.invalidArguments, "getting attr requires a target")
            }
            guard let attribute, !attribute.allSatisfy(\.isWhitespace) else {
                throw ABError(.invalidArguments, "getting attr requires an attribute name")
            }
        case .count:
            guard let target else {
                throw ABError(.invalidArguments, "getting count requires a css= target")
            }
            guard case .css = target else {
                throw ABError(
                    .invalidArguments,
                    "getting count requires a css= selector, not a ref",
                    details: ["target": .string(target.description)]
                )
            }
            if attribute != nil {
                throw ABError(.invalidArguments, "getting count does not take an attribute")
            }
        }
    }
}
