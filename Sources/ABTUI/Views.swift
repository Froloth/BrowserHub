/// A run of text. It wraps to the offered width; `lineLimit(_:)` cuts it with `…`.
public struct Text: TUIView, PrimitiveView {
    public typealias Body = Never

    let content: String
    var lineLimit = 0

    public init(_ content: String) {
        self.content = content
    }

    /// Shows at most `limit` lines. `nil` removes the limit.
    public func lineLimit(_ limit: Int?) -> Self {
        var copy = self
        copy.lineLimit = max(0, limit ?? 0)
        return copy
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.leaf(TextSpec(text: content, lineLimit: lineLimit), context)]
    }
}

/// Empty space that takes what is left along the axis of the enclosing stack.
public struct Spacer: TUIView, PrimitiveView {
    public typealias Body = Never

    let minLength: Int

    public init(minLength: Int = 0) {
        self.minLength = max(0, minLength)
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.leaf(SpacerSpec(axis: context.axis, minLength: minLength), context)]
    }
}

/// A line across the enclosing stack: horizontal in a `VStack`, vertical in an `HStack`.
public struct Divider: TUIView, PrimitiveView {
    public typealias Body = Never

    public init() {}

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.leaf(RuleSpec(axis: context.axis.cross), context)]
    }
}

public struct VStack<Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let spec: StackSpec
    let content: Content

    public init(alignment: HorizontalAlignment = .leading, spacing: Int = 0, @TUIBuilder content: () -> Content) {
        spec = StackSpec(axis: .vertical, horizontal: alignment, vertical: .top, spacing: max(0, spacing))
        self.content = content()
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.node(spec, context) { resolver, context in resolver.resolve(content, context) }]
    }
}

public struct HStack<Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let spec: StackSpec
    let content: Content

    public init(alignment: VerticalAlignment = .top, spacing: Int = 1, @TUIBuilder content: () -> Content) {
        spec = StackSpec(axis: .horizontal, horizontal: .leading, vertical: alignment, spacing: max(0, spacing))
        self.content = content()
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.node(spec, context) { resolver, context in resolver.resolve(content, context) }]
    }
}

/// Draws its children on top of each other, later ones above earlier ones.
public struct ZStack<Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let alignment: Alignment
    let content: Content

    public init(alignment: Alignment = .topLeading, @TUIBuilder content: () -> Content) {
        self.alignment = alignment
        self.content = content()
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.node(ZStackSpec(alignment: alignment), context) { resolver, context in
            resolver.resolve(content, context)
        }]
    }
}

/// Places its children row by row in a fixed number of columns.
public struct Grid<Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let spec: GridSpec
    let content: Content

    public init(columns: Int, spacing: Int = 1, rowSpacing: Int = 0, @TUIBuilder content: () -> Content) {
        spec = GridSpec(columns: max(1, columns), spacing: max(0, spacing), rowSpacing: max(0, rowSpacing))
        self.content = content()
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.node(spec, context) { resolver, context in resolver.resolve(content, context) }]
    }
}

/// Shows the first of its children that fits the offered space, or the last one when none fits.
public struct ViewThatFits<Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let content: Content

    public init(@TUIBuilder content: () -> Content) {
        self.content = content()
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.node(ThatFitsSpec(), context) { resolver, context in resolver.resolve(content, context) }]
    }
}
