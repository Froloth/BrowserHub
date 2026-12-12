public import ABCore

public struct PageHoverParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var target: ActionTarget
    public var expectedGeneration: Int?
    public var includeSnapshot: Bool?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        target: ActionTarget,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.target = target
        self.expectedGeneration = expectedGeneration
        self.includeSnapshot = includeSnapshot
        self.timeoutMs = timeoutMs
    }
}

public struct PageSelectParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var target: ActionTarget
    /// Option values or labels. More than one needs a `<select multiple>`.
    public var values: [String]
    public var expectedGeneration: Int?
    public var includeSnapshot: Bool?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        target: ActionTarget,
        values: [String],
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.target = target
        self.values = values
        self.expectedGeneration = expectedGeneration
        self.includeSnapshot = includeSnapshot
        self.timeoutMs = timeoutMs
    }

    /// Rejects a selection without values.
    @discardableResult
    public func validated() throws(ABError) -> Self {
        try ActionPlanner.validateSelection(values)
        return self
    }
}

public struct PageDragParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var source: ActionTarget
    public var destination: ActionTarget
    public var expectedGeneration: Int?
    public var includeSnapshot: Bool?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        source: ActionTarget,
        destination: ActionTarget,
        expectedGeneration: Int? = nil,
        includeSnapshot: Bool? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.source = source
        self.destination = destination
        self.expectedGeneration = expectedGeneration
        self.includeSnapshot = includeSnapshot
        self.timeoutMs = timeoutMs
    }
}

public struct PageScrollParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    /// The element the wheel turns over. Not together with `x` and `y`.
    public var target: ActionTarget?
    /// Viewport X in CSS pixels. Needs `y`.
    public var x: Double?
    /// Viewport Y in CSS pixels. Needs `x`.
    public var y: Double?
    public var deltaX: Double?
    /// Positive scrolls toward the end of the page. 400 when neither delta is given.
    public var deltaY: Double?
    public var expectedGeneration: Int?
    public var includeSnapshot: Bool?
    public var timeoutMs: Int?

    public init(session: SessionID, tab: TabID? = nil, target: ActionTarget? = nil) {
        self.session = session
        self.tab = tab
        self.target = target
    }

    /// The checked wheel turn these params ask for, with the default distance filled in.
    public func scrollRequest() throws(ABError) -> ScrollRequest {
        try ScrollRequest(target: target, x: x, y: y, deltaX: deltaX, deltaY: deltaY)
    }
}
