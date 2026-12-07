/// Where encoded frames go: a terminal, a pty in a test, or a recorder.
///
/// `write` returns when the bytes were handed over. While it is suspended the render actor accepts new
/// requests but renders none, which is what limits rendering to the speed of the terminal.
public protocol TerminalOutputSink: Sendable {
    func write(_ frame: ANSIFrame) async throws
}

/// One state of the screen to render. Generations count up; a higher one is newer.
public struct RenderRequest: Sendable {
    public var generation: UInt64
    public var input: RenderInput

    public init(generation: UInt64, input: RenderInput) {
        self.generation = generation
        self.input = input
    }
}

/// What a rendered frame tells the owner of the screen state.
public struct RenderFeedback: Sendable {
    /// The generation the frame shows. Generations between two frames were skipped.
    public var generation: UInt64
    public var interaction: InteractionMap
    public var geometry: [GeometryWrite]
    public var counters: PassCounters
    /// The cells the terminal shows after the frame.
    public var buffer: CellBuffer
    /// Why the sink refused the frame. The next frame repaints the whole screen.
    public var writeFailure: String?
}

public struct RenderStatistics: Sendable, Equatable {
    /// Requests received.
    public var submitted = 0
    /// Requests that were replaced by a newer one before a pass could start.
    public var skipped = 0
    /// Render passes run.
    public var passes = 0
    public var framesWritten = 0
    public var writeFailures = 0
    /// Texts shaped on child tasks ahead of layout.
    public var textsShapedAhead = 0

    public init() {}
}

/// Shapes one text. The default is `TextShaper.shape`; tests inject a slow one.
public typealias TextShapeFunction = @Sendable (TextShapeRequest) async -> ShapedText

/// Renders off the session's executor: evaluates, shapes text on child tasks, lays out, paints, encodes
/// and hands the frame to the sink.
///
/// Backpressure is latest-wins. While a pass or a write is in flight, new requests replace each other in
/// a single slot. When the write returns, one pass renders the newest state: if generations 1 to 3
/// arrive while frame 0 is being written, 1 and 2 are never rendered. The slots changed in a skipped
/// generation stay marked, so the pass that does run evaluates everything that changed since the last
/// one.
public actor TUIRenderActor {
    /// One element per rendered pass, in order.
    nonisolated public let feedback: AsyncStream<RenderFeedback>

    public private(set) var statistics = RenderStatistics()

    private let feedbackContinuation: AsyncStream<RenderFeedback>.Continuation
    private let sink: any TerminalOutputSink
    private let shape: TextShapeFunction
    private var pipeline: RenderPipeline
    /// The newest request no pass has started for.
    private var pending: RenderRequest?
    private var drain: Task<Void, Never>?
    private var isShutDown = false

    /// Texts handed to one child task. Shaping a short text costs less than starting a task.
    private static let textsPerTask = 8

    public init(
        root: any TUIView,
        sink: any TerminalOutputSink,
        shape: @escaping TextShapeFunction = { TextShaper.shape($0) }
    ) {
        pipeline = RenderPipeline(root: root)
        self.sink = sink
        self.shape = shape
        (feedback, feedbackContinuation) = AsyncStream.makeStream(of: RenderFeedback.self)
    }

    /// Hands over a state to render and returns at once.
    public func submit(_ request: RenderRequest) {
        guard !isShutDown else { return }
        statistics.submitted += 1
        merge(request)
        guard drain == nil else { return }
        drain = Task { await self.renderPending() }
    }

    /// Makes the next frame repaint the whole screen, for example after the terminal was cleared.
    public func invalidateScreen() {
        pipeline.invalidateScreen()
    }

    /// Stops rendering. A pass in flight ends first; requests after this are ignored.
    public func shutdown() async {
        isShutDown = true
        pending = nil
        let running = drain
        running?.cancel()
        await running?.value
        feedbackContinuation.finish()
    }

    private func merge(_ request: RenderRequest) {
        guard let held = pending else {
            pending = request
            return
        }
        statistics.skipped += 1
        // Messages to an actor may overtake each other, so the generation decides which state is newer.
        let isNewer = request.generation >= held.generation
        var newer = isNewer ? request : held
        let older = isNewer ? held : request
        newer.input.dirty.formUnion(older.input.dirty)
        newer.input.scrolls = older.input.scrolls + newer.input.scrolls
        pending = newer
    }

    private func renderPending() async {
        while let request = pending, !Task.isCancelled {
            pending = nil
            await render(request)
        }
        drain = nil
    }

    private func render(_ request: RenderRequest) async {
        pipeline.begin(request.input)
        let texts = pipeline.textRequests()
        if !texts.isEmpty {
            pipeline.supply(await shapeAhead(texts))
            statistics.textsShapedAhead += texts.count
        }
        let output = pipeline.finish()
        statistics.passes += 1
        var failure: String?
        if !output.frame.isEmpty {
            do {
                try await sink.write(output.frame)
                statistics.framesWritten += 1
            } catch {
                failure = String(describing: error)
                statistics.writeFailures += 1
                pipeline.invalidateScreen()
            }
        }
        feedbackContinuation.yield(RenderFeedback(
            generation: request.generation, interaction: output.interaction, geometry: output.geometry,
            counters: output.counters, buffer: output.buffer, writeFailure: failure
        ))
    }

    /// Shapes `requests` on child tasks. The results come back in request order, so the text cache
    /// fills the same way on every run.
    private func shapeAhead(_ requests: [TextShapeRequest]) async -> [SuppliedText] {
        let shaper = shape
        let size = Self.textsPerTask
        return await withTaskGroup(of: (Int, [SuppliedText]).self) { group in
            for start in stride(from: 0, to: requests.count, by: size) {
                let slice = Array(requests[start..<min(requests.count, start + size)])
                group.addTask {
                    var shaped: [SuppliedText] = []
                    for request in slice {
                        shaped.append(SuppliedText(request: request, shaped: await shaper(request)))
                    }
                    return (start, shaped)
                }
            }
            var chunks: [(Int, [SuppliedText])] = []
            for await chunk in group {
                chunks.append(chunk)
            }
            return chunks.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
    }
}
