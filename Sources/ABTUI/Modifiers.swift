/// A view with colors and text attributes applied.
///
/// Style modifiers called one after another merge into the single `TUIStyle` held here: the chain
/// `.foreground(.red).bold().underline()` builds one `StyledView` with one style, not three wrappers.
/// The style is a constant of the view value, so a row repeated a thousand times shares it and
/// evaluation applies it once per row.
public struct StyledView<Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let content: Content
    public let style: TUIStyle

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        var styled = context
        styled.style = context.style.resolving(style)
        return resolver.resolve(content, styled)
    }

    public func style(_ patch: TUIStyle) -> Self {
        Self(content: content, style: style.merging(patch))
    }

    public func foreground(_ color: TUIColor) -> Self {
        style(TUIStyle(foreground: color))
    }

    public func bold(_ isOn: Bool = true) -> Self {
        Self(content: content, style: style.setting(.bold, isOn))
    }

    public func dim(_ isOn: Bool = true) -> Self {
        Self(content: content, style: style.setting(.dim, isOn))
    }

    public func underline(_ isOn: Bool = true) -> Self {
        Self(content: content, style: style.setting(.underline, isOn))
    }
}

/// A view with layout traits or an identity attached. It adds no node of its own.
public struct TraitView<Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let content: Content
    let patch: TraitPatch

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        var patched = context
        patch.apply(to: &patched)
        return resolver.resolve(content, patched)
    }
}

struct TraitPatch: Sendable {
    var grow: Int?
    var priority: Int?
    var id: ItemKey?
    var focusSlot: SlotID<Bool>?
    var isDisabled = false

    /// The modifier written last is applied first, so a value that is already set wins.
    func apply(to context: inout ResolveContext) {
        context.pending.grow = context.pending.grow ?? grow
        context.pending.priority = context.pending.priority ?? priority
        context.pending.focusSlot = context.pending.focusSlot ?? focusSlot
        if let id, context.pending.explicitID == nil {
            context.pending.explicitID = id
            context.position = NodePosition.mix(~NodePosition.seed, id.stableHash)
        }
        if isDisabled, !context.isDisabled {
            context.isDisabled = true
            context.style = context.style.adding(.dim)
        }
    }
}

/// A view wrapped in a node that changes its layout or draws around it.
public struct LayoutModifiedView<Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let content: Content
    let spec: any NodeSpec
    var style = TUIStyle.plain

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        var styled = context
        styled.style = context.style.resolving(style)
        return [resolver.node(spec, styled) { resolver, context in resolver.resolve(content, context) }]
    }
}

extension TUIView {
    public func style(_ style: TUIStyle) -> StyledView<Self> {
        StyledView(content: self, style: style)
    }

    public func foreground(_ color: TUIColor) -> StyledView<Self> {
        style(TUIStyle(foreground: color))
    }

    public func bold(_ isOn: Bool = true) -> StyledView<Self> {
        style(TUIStyle.plain.setting(.bold, isOn))
    }

    public func dim(_ isOn: Bool = true) -> StyledView<Self> {
        style(TUIStyle.plain.setting(.dim, isOn))
    }

    public func underline(_ isOn: Bool = true) -> StyledView<Self> {
        style(TUIStyle.plain.setting(.underline, isOn))
    }

    /// Fills the view's rectangle with `color` and makes it the background of the text inside.
    public func background(_ color: TUIColor) -> LayoutModifiedView<Self> {
        LayoutModifiedView(content: self, spec: BackgroundSpec(), style: TUIStyle(background: color))
    }

    public func padding(_ insets: EdgeInsets) -> LayoutModifiedView<Self> {
        LayoutModifiedView(content: self, spec: PaddingSpec(insets: insets))
    }

    public func padding(_ length: Int = 1) -> LayoutModifiedView<Self> {
        padding(EdgeInsets(all: length))
    }

    public func padding(horizontal: Int = 0, vertical: Int = 0) -> LayoutModifiedView<Self> {
        padding(EdgeInsets(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal))
    }

    /// Fixes or limits the view's size. Pass `.max` as a maximum to take all the offered space.
    public func frame(
        width: Int? = nil,
        height: Int? = nil,
        minWidth: Int? = nil,
        maxWidth: Int? = nil,
        minHeight: Int? = nil,
        maxHeight: Int? = nil,
        alignment: Alignment = .topLeading
    ) -> LayoutModifiedView<Self> {
        let cols = FrameSpec.Limit(fixed: width, minimum: minWidth, maximum: maxWidth)
        let rows = FrameSpec.Limit(fixed: height, minimum: minHeight, maximum: maxHeight)
        return LayoutModifiedView(content: self, spec: FrameSpec(cols: cols, rows: rows, alignment: alignment))
    }

    public func border(_ style: BorderStyle = .single) -> LayoutModifiedView<Self> {
        LayoutModifiedView(content: self, spec: BorderSpec(border: style))
    }

    /// Writes the view's screen rectangle to a slot after each layout.
    public func geometry(_ rect: TUIBinding<CellRect>) -> LayoutModifiedView<Self> {
        LayoutModifiedView(content: self, spec: GeometrySpec(slot: rect.id))
    }

    /// Shares the space a stack has left over. A larger weight takes a larger share.
    public func grow(_ weight: Int = 1) -> TraitView<Self> {
        TraitView(content: self, patch: TraitPatch(grow: max(0, weight)))
    }

    /// In a row that is too full, views with a lower priority shrink first.
    public func priority(_ value: Int) -> TraitView<Self> {
        TraitView(content: self, patch: TraitPatch(priority: value))
    }

    /// Gives the view an identity that does not depend on its position.
    public func id(_ id: some Hashable & Sendable) -> TraitView<Self> {
        TraitView(content: self, patch: TraitPatch(id: ItemKey(id)))
    }

    /// Mirrors keyboard focus in a slot. Writing `true` to the slot moves the focus to this view.
    public func focused(_ isFocused: TUIBinding<Bool>) -> TraitView<Self> {
        TraitView(content: self, patch: TraitPatch(focusSlot: isFocused.id))
    }

    /// Takes the controls inside out of focus navigation and draws them dimmed.
    public func disabled(_ isDisabled: Bool = true) -> TraitView<Self> {
        TraitView(content: self, patch: TraitPatch(isDisabled: isDisabled))
    }
}
