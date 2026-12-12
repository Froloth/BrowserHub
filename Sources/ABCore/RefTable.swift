/// What a ref points at, with the role and name the caller saw when the ref was last delivered.
public struct RefTarget: Sendable, Equatable {
    public var ref: Ref
    public var key: NodeKey
    public var role: String
    public var name: String
}

/// The refs of one tab.
///
/// A ref exists only after a snapshot that contains it was delivered. A main-frame navigation starts a
/// new generation with an empty table, so a ref from the old page can never name an element of the new
/// page. Whether the node behind a ref still exists is checked by the engine when the ref is used.
public struct RefTable: Sendable {
    public private(set) var generation = 1
    private var nextElement = 1
    private var nextFrame = 1
    private var refs: [NodeKey: Ref] = [:]
    private var targets: [Ref: RefTarget] = [:]

    public init() {}

    public var count: Int { targets.count }
    public var isEmpty: Bool { targets.isEmpty }

    /// Gives every addressable node its ref, in document order. A node seen before in this generation
    /// keeps its ref; a new node gets the next number. Numbers are not reused within a generation.
    public mutating func assign(to nodes: inout [SnapshotNode]) {
        for index in nodes.indices {
            if let key = nodes[index].key, nodes[index].isInteractive || nodes[index].role == AXRole.iframe {
                let ref = refs[key] ?? makeRef(isFrame: nodes[index].role == AXRole.iframe)
                refs[key] = ref
                targets[ref] = RefTarget(ref: ref, key: key, role: nodes[index].role, name: nodes[index].name)
                nodes[index].ref = ref
            }
            assign(to: &nodes[index].children)
        }
    }

    /// Call when the main frame loads a new document. Same-document navigation does not count.
    public mutating func mainFrameNavigated() {
        generation += 1
        nextElement = 1
        nextFrame = 1
        refs.removeAll()
        targets.removeAll()
    }

    /// Call when a child frame loads a new document or is removed. Only refs to nodes of that frame go.
    public mutating func frameInvalidated(frameID: String) {
        for (key, ref) in refs where key.document.frameID == frameID {
            refs[key] = nil
            targets[ref] = nil
        }
    }

    /// Looks a ref up. With `expectedGeneration`, a ref from another generation is rejected even if
    /// the same text is valid again; callers that share a session use this.
    public func resolve(_ ref: Ref, expectedGeneration: Int? = nil) throws(ABError) -> RefTarget {
        var details: [String: JSONValue] = ["ref": .string(ref.description), "generation": .number(Double(generation))]
        if let expectedGeneration, expectedGeneration != generation {
            details["expectedGeneration"] = .number(Double(expectedGeneration))
            throw ABError(
                .staleRef, "\(ref) belongs to generation \(expectedGeneration), the page is at \(generation)",
                hint: Self.hint, details: details)
        }
        guard let target = targets[ref] else {
            throw ABError(
                .staleRef, "\(ref) does not name anything on the current page", hint: Self.hint, details: details)
        }
        return target
    }

    private static let hint = "run `snapshot` and use a ref from its output"

    private mutating func makeRef(isFrame: Bool) -> Ref {
        if isFrame {
            defer { nextFrame += 1 }
            return .frame(nextFrame)
        }
        defer { nextElement += 1 }
        return .element(nextElement)
    }
}
