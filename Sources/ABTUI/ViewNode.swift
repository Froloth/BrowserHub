/// A stable identity given by `.id(_:)`, `ForEach` or `List`.
public enum ItemKey: Sendable, Hashable, CustomStringConvertible {
    case integer(Int)
    case text(String)

    public init(_ value: some Hashable & Sendable) {
        if let integer = value as? Int {
            self = .integer(integer)
        } else if let text = value as? String {
            self = .text(text)
        } else {
            self = .text(String(reflecting: value))
        }
    }

    public var description: String {
        switch self {
        case .integer(let value): return String(value)
        case .text(let value): return value
        }
    }

    /// FNV-1a over the key's bytes. Unlike `Hasher` it gives the same value in every process, which keeps
    /// node identities and therefore golden output stable.
    var stableHash: UInt64 {
        switch self {
        case .integer(let value):
            return NodePosition.mix(0x9E37_79B9_7F4A_7C15, UInt64(bitPattern: Int64(value)))
        case .text(let value):
            return value.utf8.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3 }
        }
    }
}

/// Structural position of a view among its siblings, folded into one number.
enum NodePosition {
    static let seed: UInt64 = 0x51_7C_C1_B7_27_22_0A_95

    static func mix(_ position: UInt64, _ component: UInt64) -> UInt64 {
        var value = (position ^ component) &* 0x9E37_79B9_7F4A_7C15
        value ^= value >> 32
        return value &* 0xD6E8_FEB8_6659_FD93
    }
}

/// Per-node values that a parent layout or the input router reads.
struct NodeTraits: Sendable, Equatable {
    var grow: Int?
    var priority: Int?
    var explicitID: ItemKey?
    var focusSlot: SlotID<Bool>?
    var isDisabled = false
}

/// How a node reacts to input. Kept outside `NodeSpec` because closures cannot be compared.
enum NodeInteraction: Sendable {
    case textInput(TextInputTarget)
    case button(TUIAction)
}

struct TextInputTarget: Sendable {
    var text: TUIBinding<String>
    var onSubmit: TUIAction?
}

/// The kind of a node and everything its layout depends on.
protocol NodeSpec: Sendable {
    /// One line for `treeDump()`. It must never contain secret text.
    var label: String { get }
    /// A transparent node with one child takes that child's grow weight and priority.
    var isTransparent: Bool { get }
    /// The axis children are stacked along, when the node decides it.
    var childAxis: Axis? { get }
    func intrinsicGrow(along axis: Axis) -> Int
    func isEqual(to other: any NodeSpec) -> Bool
    func layout(_ node: ViewNode, _ proposal: ProposedCellSize, _ engine: inout LayoutEngine) -> LayoutBox
    /// The narrowest width the node can be squeezed to in a row that is too full.
    func minimumCols(_ node: ViewNode, _ engine: inout LayoutEngine) -> Int
}

extension NodeSpec {
    var isTransparent: Bool { false }
    var childAxis: Axis? { nil }

    func intrinsicGrow(along _: Axis) -> Int { 0 }

    /// Rigid by default: the node keeps the width it asks for.
    func minimumCols(_ node: ViewNode, _ engine: inout LayoutEngine) -> Int {
        engine.layout(node, .unspecified).size.cols
    }
}

extension NodeSpec where Self: Equatable {
    func isEqual(to other: any NodeSpec) -> Bool {
        (other as? Self) == self
    }
}

/// A view that reads slots. The resolver keeps it so it can evaluate the view again when one of those
/// slots changes, without evaluating the views around it.
protocol ScopedView: Sendable {
    func resolveScope(_ resolver: inout Resolver, _ context: ResolveContext) -> (node: ViewNode, mask: SlotMask)
}

struct ScopeRecord: Sendable {
    var view: any ScopedView
    var context: ResolveContext
    /// Slots the view itself read. Reads of nested scopes are not included.
    var mask: SlotMask
}

/// One node of the evaluated view tree. The tree is a `Sendable` value: a render pass on another task
/// works on a snapshot of it.
struct ViewNode: Sendable {
    var spec: any NodeSpec
    var traits: NodeTraits
    var style: TUIStyle
    var children: [Self]
    /// Identity across passes. The layout cache and focus are keyed by it.
    var serial: Int
    /// Position among the siblings, used to find the same node again after its parent is re-evaluated.
    var position: UInt64
    /// Pass in which this subtree last changed.
    var stamp: UInt64
    /// Pass in which the node itself or its list of children last changed. Changes inside a child leave it.
    var coreStamp: UInt64
    /// Slots read anywhere in the subtree.
    var dependencies = SlotMask()
    /// True when the subtree holds a node whose layout keeps state between passes.
    var isStateful = false
    var scope: ScopeRecord?
    var interaction: NodeInteraction?
}

/// What a container saw of a child while it computed its own layout. If a changed child still answers
/// every observation the same way, the container's old result is still right.
struct Observation: Sendable {
    enum Probe: Sendable, Equatable {
        case size(ProposedCellSize, CellSize)
        case minimum(Int)
        case flex(Axis, FlexTraits)
    }

    var serial: Int
    var probe: Probe
}

struct FlexTraits: Sendable, Equatable {
    var grow: Int
    var priority: Int
}

/// What the painter draws for a box besides its children.
enum BoxDecoration: Sendable {
    case plain
    case text(ShapedText)
    case field(FieldContent)
    case rule(Character)
    case border(BorderStyle)
    case fill
}

struct FieldContent: Sendable, Equatable {
    var text: String
    var cols: Int
    var isPlaceholder: Bool
}

/// The laid-out form of a node. Child origins are relative to the box, so a box that moves is still valid.
struct LayoutBox: Sendable {
    var serial: Int
    var stamp: UInt64
    var coreStamp: UInt64
    var size: CellSize
    var style: TUIStyle
    var decoration = BoxDecoration.plain
    var children: [PlacedBox] = []
    /// Children are not drawn outside the box.
    var clips = false
    /// The painter reports the box's screen rectangle for input routing.
    var isTarget = false
    /// The painter reports the box's screen rectangle as a region that scrolls.
    var isScrollRegion = false
    var geometry: SlotID<CellRect>?
    var observations: [Observation] = []
    /// False when the children of the box do not match the node's children one to one.
    var isPatchable = true
    /// Value of `ScrollStore.epoch` when the box was computed. A box that holds scrolling content is
    /// only good for the scroll state it was laid out with.
    var epoch: UInt64 = 0

    init(_ node: ViewNode, size: CellSize = .zero) {
        serial = node.serial
        stamp = node.stamp
        coreStamp = node.coreStamp
        style = node.style
        self.size = size
    }
}

struct PlacedBox: Sendable {
    var origin: CellPoint
    /// The proposal that produced `box`.
    var proposal: ProposedCellSize
    var box: LayoutBox
}
