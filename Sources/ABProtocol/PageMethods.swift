public import ABCore

public struct PageOpenParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var url: PageURL
    public var timeoutMs: Int?

    public init(session: SessionID, tab: TabID? = nil, url: PageURL, timeoutMs: Int? = nil) {
        self.session = session
        self.tab = tab
        self.url = url
        self.timeoutMs = timeoutMs
    }
}

public struct PageNavigationResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var title: String
    public var generation: Int
    public var navigated: Bool

    public init(tab: String, url: String, title: String, generation: Int, navigated: Bool) {
        self.tab = tab
        self.url = url
        self.title = title
        self.generation = generation
        self.navigated = navigated
    }
}

public struct PageSnapshotParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var mode: SnapshotMode?
    /// Emit only the subtree of this element or frame ref.
    public var scope: Ref?
    /// Levels to keep; top-level nodes are at depth 1.
    public var depth: Int?
    /// Emit only what is in the viewport.
    public var viewport: Bool?
    /// Emit only what changed since the previous snapshot of the same mode.
    public var diff: Bool?
    /// Size budget for the text form, at four bytes per token.
    public var maxTokens: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        mode: SnapshotMode? = nil,
        scope: Ref? = nil,
        depth: Int? = nil,
        viewport: Bool? = nil,
        diff: Bool? = nil,
        maxTokens: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.mode = mode
        self.scope = scope
        self.depth = depth
        self.viewport = viewport
        self.diff = diff
        self.maxTokens = maxTokens
    }

    /// Rejects option combinations that make no sense together.
    @discardableResult
    public func validated() throws(ABError) -> Self {
        try SnapshotAssembler.validate(
            mode: mode ?? .interactive, hasScope: scope != nil, maxDepth: depth, maxTokens: maxTokens,
            diff: diff ?? false)
        return self
    }
}

public struct PageClickParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var target: ActionTarget
    public var button: MouseButton?
    public var doubleClick: Bool?
    public var expectedGeneration: Int?
    public var includeSnapshot: Bool?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        target: ActionTarget,
        button: MouseButton? = nil,
        doubleClick: Bool? = nil,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.target = target
        self.button = button
        self.doubleClick = doubleClick
        self.expectedGeneration = expectedGeneration
        self.includeSnapshot = includeSnapshot
        self.timeoutMs = timeoutMs
    }
}

public struct PageFillParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var target: ActionTarget
    public var value: String
    public var expectedGeneration: Int?
    public var includeSnapshot: Bool?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        target: ActionTarget,
        value: String,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.target = target
        self.value = value
        self.expectedGeneration = expectedGeneration
        self.includeSnapshot = includeSnapshot
        self.timeoutMs = timeoutMs
    }
}

public struct PageTypeParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var target: ActionTarget
    public var text: String
    public var expectedGeneration: Int?
    public var includeSnapshot: Bool?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        target: ActionTarget,
        text: String,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.target = target
        self.text = text
        self.expectedGeneration = expectedGeneration
        self.includeSnapshot = includeSnapshot
        self.timeoutMs = timeoutMs
    }
}

public struct PagePressParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var key: String
    public var target: ActionTarget?
    public var expectedGeneration: Int?
    public var includeSnapshot: Bool?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        key: String,
        target: ActionTarget? = nil,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.key = key
        self.target = target
        self.expectedGeneration = expectedGeneration
        self.includeSnapshot = includeSnapshot
        self.timeoutMs = timeoutMs
    }
}

public struct ActionResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var navigated: Bool
    public var domChanged: Bool
    public var snapshot: Snapshot?
    public var openedTab: TabID?

    public init(
        tab: String,
        url: String,
        generation: Int,
        navigated: Bool,
        domChanged: Bool,
        snapshot: Snapshot? = nil,
        openedTab: TabID? = nil
    ) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.navigated = navigated
        self.domChanged = domChanged
        self.snapshot = snapshot
        self.openedTab = openedTab
    }
}

public struct PageWaitParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var target: ActionTarget?
    public var state: TargetWaitState?
    public var text: String?
    public var url: String?
    public var load: Bool?
    public var fn: String?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        target: ActionTarget? = nil,
        state: TargetWaitState? = nil,
        text: String? = nil,
        url: String? = nil,
        load: Bool? = nil,
        fn: String? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.target = target
        self.state = state
        self.text = text
        self.url = url
        self.load = load
        self.fn = fn
        self.timeoutMs = timeoutMs
    }

    public func waitSpec() throws(ABError) -> WaitSpec {
        try WaitSpec(
            target: target,
            state: state ?? .visible,
            text: text,
            urlSubstring: url,
            loadComplete: load ?? false,
            predicateJS: fn
        ).validated()
    }
}

public struct PageWaitResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var matched: Bool

    public init(tab: String, url: String, generation: Int, matched: Bool) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.matched = matched
    }
}

public struct PageEvalParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var expression: String
    public var timeoutMs: Int?

    public init(session: SessionID, tab: TabID? = nil, expression: String, timeoutMs: Int? = nil) {
        self.session = session
        self.tab = tab
        self.expression = expression
        self.timeoutMs = timeoutMs
    }
}

public struct PageEvalResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var value: JSONValue

    public init(tab: String, url: String, generation: Int, value: JSONValue) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.value = value
    }
}

public struct PageScreenshotParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var outputPath: String?
    public var fullPage: Bool?
    public var inline: Bool?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        outputPath: String? = nil,
        fullPage: Bool? = nil,
        inline: Bool? = nil
    ) {
        self.session = session
        self.tab = tab
        self.outputPath = outputPath
        self.fullPage = fullPage
        self.inline = inline
    }
}

public struct PageScreenshotResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var path: String?
    public var bytes: Int
    public var base64: String?

    public init(tab: String, url: String, generation: Int, path: String? = nil, bytes: Int, base64: String? = nil) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.path = path
        self.bytes = bytes
        self.base64 = base64
    }
}

public struct PageGetParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var property: PageProperty
    public var target: ActionTarget?
    public var attribute: String?
    public var expectedGeneration: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        property: PageProperty,
        target: ActionTarget? = nil,
        attribute: String? = nil,
        expectedGeneration: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.property = property
        self.target = target
        self.attribute = attribute
        self.expectedGeneration = expectedGeneration
    }
}

public struct PageGetResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var property: PageProperty
    public var value: JSONValue

    public init(tab: String, url: String, generation: Int, property: PageProperty, value: JSONValue) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.property = property
        self.value = value
    }
}

public struct PageHistoryParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var timeoutMs: Int?

    public init(session: SessionID, tab: TabID? = nil, timeoutMs: Int? = nil) {
        self.session = session
        self.tab = tab
        self.timeoutMs = timeoutMs
    }
}
