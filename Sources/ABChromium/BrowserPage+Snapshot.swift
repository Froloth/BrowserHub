public import ABCore

/// What `BrowserPage.snapshot(request:)` should deliver.
public struct SnapshotRequest: Sendable, Equatable {
    public var mode: SnapshotMode
    /// Emit only the subtree of this element or frame ref.
    public var scope: Ref?
    /// Levels to keep; top-level nodes are at depth 1.
    public var maxDepth: Int?
    /// Emit only what is in the viewport.
    public var viewportOnly: Bool
    /// Emit only what changed since the previous snapshot of the same mode.
    public var diff: Bool
    /// Size budget for the text form, at four bytes per token.
    public var maxTokens: Int?

    public init(
        mode: SnapshotMode = .interactive,
        scope: Ref? = nil,
        maxDepth: Int? = nil,
        viewportOnly: Bool = false,
        diff: Bool = false,
        maxTokens: Int? = nil
    ) {
        self.mode = mode
        self.scope = scope
        self.maxDepth = maxDepth
        self.viewportOnly = viewportOnly
        self.diff = diff
        self.maxTokens = maxTokens
    }

    /// Rejects option combinations that make no sense together.
    @discardableResult
    public func validated() throws(ABError) -> Self {
        try SnapshotAssembler.validate(
            mode: mode, hasScope: scope != nil, maxDepth: maxDepth, maxTokens: maxTokens, diff: diff)
        return self
    }
}

extension BrowserPage {
    public func collectRawSnapshot(collectViewport: Bool = false) async throws(ABError) -> CollectedRawSnapshot {
        try await ensureAttached()
        return try await SnapshotCollector.collect(on: self, collectViewport: collectViewport)
    }

    public func snapshot(mode: SnapshotMode = .interactive) async throws(ABError) -> Snapshot {
        try await snapshot(request: SnapshotRequest(mode: mode))
    }

    /// Takes a snapshot. Only refs of nodes that are delivered are registered; `text` mode registers none.
    public func snapshot(request: SnapshotRequest) async throws(ABError) -> Snapshot {
        try request.validated()
        try await ensureAttached()
        let scopeKey = try request.scope.map { ref throws(ABError) in try refs.resolve(ref).key }
        let collected = try await SnapshotCollector.collect(on: self, collectViewport: request.viewportOnly)
        let header = Snapshot(
            tab: tabID.rawValue, url: collected.url, title: collected.title, generation: refs.generation, nodes: [])
        let options = SnapshotOptions(
            mode: request.mode, viewportOnly: request.viewportOnly, scopeKey: scopeKey,
            maxDepth: request.maxDepth, maxTokens: request.maxTokens)
        let previous: Snapshot?? = request.diff ? .some(diffBaselines[DiffBaselineKey(diffOptions: options)]) : nil
        guard let assembled = SnapshotAssembler.assemble(
            collected.raw, header: header, options: options, diff: previous, refs: &refs)
        else {
            let ref = request.scope.map(\.description) ?? ""
            throw ABError(
                .staleRef, "\(ref) is not on the current page",
                hint: "run `snapshot` and use a ref from its output",
                details: ["ref": .string(ref), "generation": .number(Double(refs.generation))])
        }
        if let baseline = assembled.baseline, let key = assembled.baselineKey {
            diffBaselines[key] = baseline
        }
        return assembled.snapshot
    }
}
