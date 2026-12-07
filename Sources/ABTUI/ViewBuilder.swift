/// A piece of a screen. A view is a `Sendable` value: it holds no state and reads none while it is built.
///
/// State lives in a `SlotStore`. A view reads it inside a `SlotScope`, or through a binding handed to a
/// control, and both record what they read so that a write re-evaluates only those views.
public protocol TUIView: Sendable {
    associatedtype Body: TUIView

    @TUIBuilder var body: Body { get }
}

extension Never: TUIView {
    public var body: Never {
        fatalError("Never has no body")
    }
}

/// A built-in view that produces nodes directly instead of through `body`.
protocol PrimitiveView {
    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode]
}

extension TUIView where Body == Never {
    public var body: Never {
        fatalError("a primitive view has no body")
    }
}

@resultBuilder
public enum TUIBuilder {
    public static func buildBlock() -> EmptyView {
        EmptyView()
    }

    public static func buildBlock<Content: TUIView>(_ content: Content) -> Content {
        content
    }

    public static func buildBlock<each Content: TUIView>(
        _ content: repeat each Content
    ) -> TupleView<repeat each Content> {
        TupleView(repeat each content)
    }

    public static func buildOptional<Content: TUIView>(_ content: Content?) -> OptionalView<Content> {
        OptionalView(content: content)
    }

    public static func buildEither<First: TUIView, Second: TUIView>(
        first content: First
    ) -> ConditionalView<First, Second> {
        .first(content)
    }

    public static func buildEither<First: TUIView, Second: TUIView>(
        second content: Second
    ) -> ConditionalView<First, Second> {
        .second(content)
    }
}

public struct EmptyView: TUIView, PrimitiveView {
    public typealias Body = Never

    public init() {}

    func resolve(_: inout Resolver, _: ResolveContext) -> [ViewNode] {
        []
    }
}

/// The views of one builder block, in order.
public struct TupleView<each Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let content: (repeat each Content)

    public init(_ content: repeat each Content) {
        self.content = (repeat each content)
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        var nodes: [ViewNode] = []
        var index: UInt64 = 0
        for child in repeat each content {
            nodes += resolver.resolve(child, context.child(index))
            index += 1
        }
        return nodes
    }
}

/// The result of `if` without `else` in a builder.
public struct OptionalView<Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let content: Content?

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        guard let content else { return [] }
        return resolver.resolve(content, context.child(1))
    }
}

/// The result of `if`/`else` or `switch` in a builder. Each branch has its own identity.
public enum ConditionalView<First: TUIView, Second: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    case first(First)
    case second(Second)

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        switch self {
        case .first(let content): return resolver.resolve(content, context.child(1))
        case .second(let content): return resolver.resolve(content, context.child(2))
        }
    }
}

/// Groups views without adding a layout of its own.
public struct Group<Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let content: Content

    public init(@TUIBuilder _ content: () -> Content) {
        self.content = content()
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        resolver.resolve(content, context)
    }
}

/// One view per element of a collection. The element's id gives each view its identity.
public struct ForEach<Element: Sendable, Content: TUIView>: TUIView, PrimitiveView {
    public typealias Body = Never

    let elements: [Element]
    let keys: [ItemKey]
    let content: @Sendable (Element) -> Content

    public init<Data: Sequence, ID: Hashable & Sendable>(
        _ data: Data,
        id: KeyPath<Element, ID>,
        @TUIBuilder content: @escaping @Sendable (Element) -> Content
    ) where Data.Element == Element {
        elements = Array(data)
        keys = elements.map { ItemKey($0[keyPath: id]) }
        self.content = content
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        var nodes: [ViewNode] = []
        for (element, key) in zip(elements, keys) {
            nodes += resolver.resolve(content(element), context.child(key.stableHash))
        }
        return nodes
    }
}

extension ForEach where Element == Int {
    public init(_ range: Range<Int>, @TUIBuilder content: @escaping @Sendable (Int) -> Content) {
        self.init(range, id: \.self, content: content)
    }
}

/// Evaluates its content with access to slots and re-evaluates it when one of the slots it read changes.
///
/// The scope is one node of the tree. Several views built inside it are laid out along the axis of the
/// enclosing stack without spacing; wrap them in a stack to choose another layout.
public struct SlotScope<Content: TUIView>: TUIView, PrimitiveView, ScopedView {
    public typealias Body = Never

    let content: @Sendable (inout SlotReader) -> Content

    public init(@TUIBuilder _ content: @escaping @Sendable (inout SlotReader) -> Content) {
        self.content = content
    }

    func resolve(_ resolver: inout Resolver, _ context: ResolveContext) -> [ViewNode] {
        [resolver.scoped(self, context)]
    }

    func resolveScope(
        _ resolver: inout Resolver, _ context: ResolveContext
    ) -> (node: ViewNode, mask: SlotMask) {
        let tracked = resolver.store.withDependencyTracking { slots in content(&slots) }
        let spec = PassthroughSpec(name: "scope", axis: context.axis)
        let node = resolver.node(spec, context) { resolver, context in
            resolver.resolve(tracked.result, context)
        }
        return (node, tracked.mask)
    }
}
