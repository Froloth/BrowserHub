/// A one-line text input bound to a string slot.
public struct TextField: TUIView, PrimitiveView, ScopedView {
    public typealias Body = Never

    let placeholder: String
    let text: TUIBinding<String>
    let onSubmit: TUIAction?

    public init(_ placeholder: String, text: TUIBinding<String>, onSubmit: TUIAction? = nil) {
        self.placeholder = placeholder
        self.text = text
        self.onSubmit = onSubmit
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.scoped(self, context)]
    }

    func resolveScope(
        _ resolver: inout Resolver, _ context: ResolveContext
    ) -> (node: ViewNode, mask: SlotMask) {
        let tracked = resolver.store.withDependencyTracking { slots in slots.read(text) }
        let spec = FieldSpec(display: tracked.result, placeholder: placeholder, isSecure: false)
        let target = TextInputTarget(text: text, onSubmit: onSubmit)
        return (resolver.leaf(spec, context, interaction: .textInput(target)), tracked.mask)
    }
}

/// A text input that never shows what was typed.
///
/// The view tree holds one `•` per typed grapheme and nothing else. The typed text stays in the slot, so
/// it reaches neither the cell buffer nor `treeDump()`.
public struct SecureField: TUIView, PrimitiveView, ScopedView {
    public typealias Body = Never

    public static let mask: Character = "•"

    let placeholder: String
    let text: TUIBinding<String>
    let onSubmit: TUIAction?

    public init(_ placeholder: String, text: TUIBinding<String>, onSubmit: TUIAction? = nil) {
        self.placeholder = placeholder
        self.text = text
        self.onSubmit = onSubmit
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.scoped(self, context)]
    }

    func resolveScope(
        _ resolver: inout Resolver, _ context: ResolveContext
    ) -> (node: ViewNode, mask: SlotMask) {
        let tracked = resolver.store.withDependencyTracking { slots in slots.read(text).count }
        let masked = String(repeating: Self.mask, count: tracked.result)
        let spec = FieldSpec(display: masked, placeholder: placeholder, isSecure: true)
        let target = TextInputTarget(text: text, onSubmit: onSubmit)
        return (resolver.leaf(spec, context, interaction: .textInput(target)), tracked.mask)
    }
}

/// A control that starts an action when it is activated with Enter, Space or a click.
public struct Button: TUIView, PrimitiveView {
    public typealias Body = Never

    let title: String
    let action: TUIAction

    /// - Parameters:
    ///   - exclusive: Ignore further activations while a run of the action is still in flight.
    ///   - timeout: Cancel a run that takes longer.
    public init(
        _ title: String,
        exclusive: Bool = false,
        timeout: Duration? = nil,
        action: @escaping TUIAction.Body
    ) {
        self.title = title
        self.action = TUIAction(exclusive: exclusive, timeout: timeout, body: action)
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.leaf(ButtonSpec(title: title), context, interaction: .button(action))]
    }
}
