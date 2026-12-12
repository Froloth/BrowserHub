/// Which stored snapshot a `--diff` compares against.
///
/// A diff compares like with like: a `--viewport` or `--depth` diff has its own baseline, so it never
/// replaces the baseline of the whole page, and nodes it filters out are never reported as removed.
public struct DiffBaselineKey: Sendable, Hashable {
    public var mode: SnapshotMode
    public var viewportOnly: Bool
    public var maxDepth: Int?

    public init(mode: SnapshotMode, viewportOnly: Bool = false, maxDepth: Int? = nil) {
        self.mode = mode
        self.viewportOnly = viewportOnly
        self.maxDepth = maxDepth
    }

    /// The baseline a `--diff` with these options reads and replaces.
    public init(diffOptions options: SnapshotOptions) {
        self.init(mode: options.mode, viewportOnly: options.viewportOnly, maxDepth: options.maxDepth)
    }
}

/// The result of `SnapshotAssembler.assemble`.
public struct AssembledSnapshot: Sendable, Equatable {
    /// What the caller receives.
    public var snapshot: Snapshot
    /// What the next `--diff` with `baselineKey` compares against. Nil when no stored baseline changes.
    public var baseline: Snapshot?
    /// Where `baseline` is stored. Nil exactly when `baseline` is nil.
    public var baselineKey: DiffBaselineKey?
}

/// Builds the snapshot a caller receives from raw trees: normalize, cut, diff, and commit refs.
///
/// Refs are first assigned on a copy of the ref table so that cut hints can name exact refs. Only the
/// nodes that are delivered are then committed to the real table; a node that a cut left out gets no
/// ref, so a ref the caller never saw can never be used.
public enum SnapshotAssembler {
    /// Checks the option combinations that make no sense together.
    public static func validate(
        mode: SnapshotMode,
        hasScope: Bool,
        maxDepth: Int?,
        maxTokens: Int?,
        diff: Bool
    ) throws(ABError) {
        if let maxDepth, maxDepth < 1 {
            throw ABError(.invalidArguments, "depth must be at least 1")
        }
        if let maxTokens, maxTokens < 1 {
            throw ABError(.invalidArguments, "max-tokens must be at least 1")
        }
        if diff, mode == .text {
            throw ABError(
                .invalidArguments, "--diff does not work with --mode text",
                hint: "use --diff with interactive or full mode")
        }
        if diff, hasScope {
            throw ABError(
                .invalidArguments, "--diff does not work with --scope",
                hint: "run `snapshot --diff` without --scope")
        }
    }

    /// Returns nil when `options.scopeKey` names no node of the page.
    ///
    /// - Parameters:
    ///   - header: The tab, URL, title and generation; its nodes are ignored.
    ///   - previous: Nil when no diff is asked for. Otherwise the baseline stored under
    ///     `DiffBaselineKey(diffOptions: options)`, which is nil before the first such snapshot.
    ///   - refs: The tab's ref table. Refs of delivered nodes are committed to it.
    public static func assemble(
        _ raw: RawSnapshot,
        header: Snapshot,
        options: SnapshotOptions,
        diff previous: Snapshot??,
        refs: inout RefTable
    ) -> AssembledSnapshot? {
        var normalizeOptions = options
        if options.mode == .text {
            normalizeOptions.mode = .full
            normalizeOptions.maxNameLength = 0
        }
        guard var nodes = SnapshotNormalizer.normalizeScoped(raw, options: normalizeOptions) else { return nil }
        if let maxDepth = options.maxDepth {
            nodes = SnapshotBudgeter.applyDepthLimit(maxDepth, to: nodes)
        }
        var snapshot = header
        snapshot.nodes = []
        if options.mode == .text {
            snapshot.markdown = SnapshotMarkdown.render(nodes)
            return AssembledSnapshot(snapshot: budgeted(snapshot, options.maxTokens), baseline: nil, baselineKey: nil)
        }
        var preview = refs
        preview.assign(to: &nodes)
        snapshot.nodes = SnapshotBudgeter.withDepthHints(nodes)
        let full = snapshot
        if let previous {
            snapshot = SnapshotDiffer.diff(previous: previous, current: snapshot)
        }
        let uncut = snapshot
        snapshot = budgeted(snapshot, options.maxTokens)
        commitDelivered(of: &snapshot, to: &refs)

        var result = AssembledSnapshot(snapshot: snapshot, baseline: nil, baselineKey: nil)
        if let previous {
            // A token cut must not move the baseline past changes the caller has not seen yet.
            let seen = snapshot == uncut ? full : delivered(snapshot, onto: previous)
            result.baseline = withCommittedRefsOnly(seen, refs: refs)
            result.baselineKey = DiffBaselineKey(diffOptions: options)
        } else if options.scopeKey == nil, options.maxDepth == nil, options.maxTokens == nil, !options.viewportOnly {
            result.baseline = withCommittedRefsOnly(full, refs: refs)
            result.baselineKey = DiffBaselineKey(mode: options.mode)
        }
        return result
    }

    /// The baseline after only the delivered part of a cut diff: the delivered changes applied to the old
    /// baseline, or, for a first diff, the delivered nodes.
    private static func delivered(_ snapshot: Snapshot, onto previous: Snapshot?) -> Snapshot {
        var result = snapshot
        if let previous, let diff = snapshot.diff {
            result = SnapshotDiffer.applying(diff, to: previous)
            result.generation = snapshot.generation
        }
        result.diff = nil
        result.omittedNodes = nil
        result.omittedHint = nil
        return result
    }

    private static func budgeted(_ snapshot: Snapshot, _ maxTokens: Int?) -> Snapshot {
        maxTokens.map { SnapshotBudgeter.applyTokenBudget($0, to: snapshot) } ?? snapshot
    }

    /// The delivered nodes are a prefix, in document order, of the nodes the preview numbered, so the real
    /// table gives them the same refs the preview did.
    private static func commitDelivered(of snapshot: inout Snapshot, to refs: inout RefTable) {
        if var diff = snapshot.diff {
            refs.assign(to: &diff.addedOrChanged)
            snapshot.diff = diff
            snapshot.nodes = diff.addedOrChanged
        } else {
            refs.assign(to: &snapshot.nodes)
        }
    }

    /// Removes refs the table does not hold, so a later diff reports those nodes as new.
    private static func withCommittedRefsOnly(_ snapshot: Snapshot, refs: RefTable) -> Snapshot {
        func strip(_ nodes: [SnapshotNode]) -> [SnapshotNode] {
            nodes.map { node in
                var node = node
                if let ref = node.ref, (try? refs.resolve(ref))?.key != node.key {
                    node.ref = nil
                }
                node.children = strip(node.children)
                return node
            }
        }
        var result = snapshot
        result.nodes = strip(snapshot.nodes)
        return result
    }
}
