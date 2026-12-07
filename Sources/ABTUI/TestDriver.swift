/// Runs a screen without a terminal: it renders into a cell buffer, takes events and reports what each
/// pass did.
///
/// The driver is synchronous and deterministic. Time is read only through the injected clock.
public struct TUITestDriver<ClockType: Clock> where ClockType.Duration == Duration {
    /// The state of the screen. Tests write slots here and call `render()`.
    public var store: SlotStore
    public private(set) var size: CellSize
    /// Counters of the last `render()`.
    public private(set) var counters = PassCounters()
    /// Time the last `render()` took on the injected clock.
    public private(set) var lastPassDuration = Duration.zero
    /// Actions started by events and not yet taken with `takeTriggeredActions()`.
    public private(set) var triggeredActions: [ActionInvocation] = []
    /// Events no control took, oldest first.
    public private(set) var unhandledEvents: [TUIEvent] = []

    let clock: ClockType
    private var pipeline: RenderPipeline
    private var router = InputRouter()
    private var interaction = InteractionMap()
    private var scrolls: [ScrollCommand] = []
    private var buffer: CellBuffer
    private var lastFrame = ANSIFrame.empty

    public init<Root: TUIView>(
        store: SlotStore = SlotStore(),
        size: CellSize,
        clock: ClockType,
        @TUIBuilder root: () -> Root
    ) {
        self.store = store
        self.size = size
        self.clock = clock
        pipeline = RenderPipeline(root: root())
        buffer = CellBuffer(size: size)
    }

    /// Renders one frame, optionally at a new size, and returns the bytes a terminal would receive.
    @discardableResult
    public mutating func render(cols: Int? = nil, rows: Int? = nil) -> ANSIFrame {
        size = CellSize(cols: cols ?? size.cols, rows: rows ?? size.rows)
        let start = clock.now
        let dirty = store.takeDirty()
        var input = RenderInput(store: store, dirty: dirty, size: size, focus: router.focus)
        input.scrolls = scrolls
        scrolls = []
        let output = pipeline.render(input)
        for write in output.geometry {
            store.absorb(write.slot, write.rect)
        }
        interaction = output.interaction
        router.reconcile(map: interaction, store: &store)
        buffer = output.buffer
        counters = output.counters
        lastFrame = output.frame
        lastPassDuration = start.duration(to: clock.now)
        return output.frame
    }

    /// Routes one event. Slot writes take effect at once; call `render()` to see them.
    public mutating func handle(event: TUIEvent) {
        for effect in router.handle(event, map: interaction, store: &store) {
            switch effect {
            case .action(let invocation):
                triggeredActions.append(invocation)
            case .resize(let newSize):
                size = newSize
            case .scroll(let command):
                scrolls.append(command)
            case .unhandled(let event):
                unhandledEvents.append(event)
            }
        }
    }

    public mutating func takeTriggeredActions() -> [ActionInvocation] {
        defer { triggeredActions = [] }
        return triggeredActions
    }

    /// The evaluated tree with the rectangle of every node, one node per line.
    public func treeDump() -> String {
        pipeline.treeDump()
    }

    /// The text of each screen row of the last frame, without trailing blanks.
    public func plainLines() -> [String] {
        buffer.plainLines()
    }

    /// The bytes of the last frame as text.
    public func ansiFrame() -> String {
        lastFrame.text
    }

    /// The cells of the last frame.
    public var cells: CellBuffer { buffer }

    /// The `.id` of the focused control, when it has one.
    public var focusedID: ItemKey? {
        interaction.targets.first { $0.serial == router.focus }?.id
    }

    /// The screen rectangle of the control with this `.id`.
    public func rect(ofID id: some Hashable & Sendable) -> CellRect? {
        let key = ItemKey(id)
        return interaction.targets.first { $0.id == key }?.rect
    }

    /// The scroll views and lists of the last frame.
    public var scrollRegions: [ScrollRegion] { interaction.scrollRegions }

    /// The scroll state of the list or scroll view with this `.id` after the last `render()`.
    public func scrollInfo(ofID id: some Hashable & Sendable) -> ScrollInfo? {
        let key = ItemKey(id)
        return interaction.scrollRegions.first { $0.id == key }.flatMap { pipeline.scrollInfo(of: $0.serial) }
    }

    /// Scrolls the list or scroll view with this `.id` in the next `render()`. Returns false when no
    /// such region is on screen.
    @discardableResult
    public mutating func scroll(id: some Hashable & Sendable, _ motion: ScrollMotion) -> Bool {
        let key = ItemKey(id)
        guard let region = interaction.scrollRegions.first(where: { $0.id == key }) else { return false }
        scrolls.append(ScrollCommand(target: region.serial, motion: motion))
        return true
    }
}
