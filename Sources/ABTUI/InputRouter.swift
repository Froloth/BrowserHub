/// A control that can take keyboard focus, with its place on screen.
public struct FocusTarget: Sendable {
    /// Identity of the control in the view tree.
    public var serial: Int
    public var id: ItemKey?
    public var rect: CellRect
    var interaction: NodeInteraction
    var focusSlot: SlotID<Bool>?
}

/// What the last frame offers to input: the focusable controls in reading order.
public struct InteractionMap: Sendable {
    public var targets: [FocusTarget] = []

    public init() {}

    /// Collects the enabled controls of `root` that the painter placed on screen.
    init(root: ViewNode, rects: [Int: CellRect]) {
        collect(root, rects)
    }

    private mutating func collect(_ node: ViewNode, _ rects: [Int: CellRect]) {
        if let interaction = node.interaction, !node.traits.isDisabled, let rect = rects[node.serial] {
            targets.append(FocusTarget(
                serial: node.serial, id: node.traits.explicitID, rect: rect,
                interaction: interaction, focusSlot: node.traits.focusSlot
            ))
        }
        for child in node.children {
            collect(child, rects)
        }
    }
}

/// Something an event asks the owner of the screen to do.
public enum TUIEffect: Sendable {
    case action(ActionInvocation)
    case resize(CellSize)
    /// No control took the event.
    case unhandled(TUIEvent)
}

/// Routes input events to the focused control. Pure: it changes only itself and the store it is given.
public struct InputRouter: Sendable {
    /// Serial of the control that has keyboard focus.
    public private(set) var focus: Int?

    public init() {}

    public mutating func handle(
        _ event: TUIEvent, map: InteractionMap, store: inout SlotStore
    ) -> [TUIEffect] {
        switch event {
        case .resize(let size):
            return [.resize(size)]
        case .mouse(let mouse):
            return handleMouse(mouse, event, map: map, store: &store)
        case .key(let key):
            return handleKey(key, map: map, store: &store)
        }
    }

    /// Brings the focus in line with a new frame: a control that left the screen loses it, and a
    /// `.focused` slot that was set to true takes it.
    public mutating func reconcile(map: InteractionMap, store: inout SlotStore) {
        if let focus, !map.targets.contains(where: { $0.serial == focus }) {
            self.focus = nil
        }
        let requested = map.targets.first { target in
            guard let slot = target.focusSlot, target.serial != focus else { return false }
            return store.value(of: slot)
        }
        if let requested {
            focus = requested.serial
        }
        for target in map.targets {
            if let slot = target.focusSlot {
                store.set(slot, to: target.serial == focus)
            }
        }
    }

    private mutating func handleKey(
        _ key: TUIKey, map: InteractionMap, store: inout SlotStore
    ) -> [TUIEffect] {
        switch key {
        case .tab:
            moveFocus(by: 1, map: map, store: &store)
            return []
        case .backtab:
            moveFocus(by: -1, map: map, store: &store)
            return []
        default:
            guard let target = map.targets.first(where: { $0.serial == focus }) else {
                return [.unhandled(.key(key))]
            }
            return deliver(key, to: target, store: &store)
        }
    }

    private func deliver(_ key: TUIKey, to target: FocusTarget, store: inout SlotStore) -> [TUIEffect] {
        switch (target.interaction, key) {
        case let (.button(action), .enter), let (.button(action), .character(" ")):
            return [.action(ActionInvocation(source: target.serial, action: action))]
        case let (.textInput(input), .character(character)):
            store.update(input.text.id) { $0.append(character) }
            return []
        case (.textInput(let input), .backspace):
            store.update(input.text.id) { text in
                if !text.isEmpty { text.removeLast() }
            }
            return []
        case (.textInput(let input), .enter):
            guard let action = input.onSubmit else { return [.unhandled(.key(key))] }
            return [.action(ActionInvocation(source: target.serial, action: action))]
        default:
            return [.unhandled(.key(key))]
        }
    }

    private mutating func handleMouse(
        _ mouse: TUIMouseEvent, _ event: TUIEvent, map: InteractionMap, store: inout SlotStore
    ) -> [TUIEffect] {
        guard mouse.kind == .press else { return [.unhandled(event)] }
        // Later targets are drawn above earlier ones.
        guard let target = map.targets.last(where: { $0.rect.contains(mouse.position) }) else {
            return [.unhandled(event)]
        }
        setFocus(target.serial, map: map, store: &store)
        if case .button(let action) = target.interaction {
            return [.action(ActionInvocation(source: target.serial, action: action))]
        }
        return []
    }

    private mutating func moveFocus(by step: Int, map: InteractionMap, store: inout SlotStore) {
        guard !map.targets.isEmpty else { return }
        let count = map.targets.count
        let current = map.targets.firstIndex { $0.serial == focus }
        let next = current.map { ($0 + step + count) % count } ?? (step > 0 ? 0 : count - 1)
        setFocus(map.targets[next].serial, map: map, store: &store)
    }

    private mutating func setFocus(_ serial: Int, map: InteractionMap, store: inout SlotStore) {
        focus = serial
        for target in map.targets {
            if let slot = target.focusSlot {
                store.set(slot, to: target.serial == serial)
            }
        }
    }
}
