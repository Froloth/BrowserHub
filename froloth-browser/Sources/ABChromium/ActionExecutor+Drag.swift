internal import ABCore

/// Dragging: a pointer drag for canvases, sliders and pointer-event libraries, and the browser's own
/// HTML5 drag-and-drop for `draggable` elements.
///
/// Every event the page sees is one the browser sends. For a draggable source the drag is intercepted
/// (`Input.setInterceptDrags`): the browser fires `dragstart` and `drag` itself and hands the drag data to
/// CDP instead of the operating system, and `Input.dispatchDragEvent` delivers `dragenter`, `dragover` and
/// `drop` to the destination. No script creates or dispatches an event.
extension ActionExecutor {
    /// A press at `from`, a move, and a release at `to`, in the viewport of one CDP session.
    struct DragGesture {
        var from: TargetResolver.Point
        var to: TargetResolver.Point
        var sessionID: String
    }

    /// The two ends of a drag as objects of one frame's isolated world.
    struct DragHandles {
        var source: String
        var destination: String
        var sessionID: String
    }

    /// Moves between the press and the release, the last one on the destination.
    private static let dragMoveSteps = 4

    /// Whether the element or an ancestor starts an HTML5 drag. It reads the DOM and changes nothing.
    private static let isDraggableScript = """
        function() {
          let node = this;
          while (node && node.nodeType === 1) {
            if (node.draggable === true || node.getAttribute('draggable') === 'true') return true;
            node = node.parentElement;
          }
          return false;
        }
        """

    // MARK: - Steps

    /// Brings the destination into view and checks it, then reads the source again: scrolling to the
    /// destination can move the source.
    static func prepareDestination(
        state: inout ExecutionState,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        guard let destinationSpec = state.destinationSpec, let sourceSpec = state.targetSpec else {
            throw ABError(.internalError, "action plan missing a drag source or destination")
        }
        let source = try state.element(for: "mouseDrag")
        let prepared = try await TargetResolver.prepareActionableTarget(
            destinationSpec, requirement: .clickable, scrollIntoView: true, deadline: deadline, on: page)
        state.destinationElement = prepared.element
        state.destinationPoint = prepared.point
        let current = try await PageInspector.contentCenter(
            backendNodeID: source.backendNodeID, sessionID: source.sessionID, on: page)
        if let current, let before = state.clickPoint, abs(current.x - before.x) < 1, abs(current.y - before.y) < 1 {
            return
        }
        do throws(ABError) {
            let again = try await TargetResolver.prepareActionableTarget(
                sourceSpec, requirement: .clickable, scrollIntoView: false,
                deadline: min(deadline, page.clock.now + .seconds(1)), on: page)
            state.resolvedElement = again.element
            state.clickPoint = again.point
        } catch {
            throw ABError(
                .actionFailed, "the drag source left the view when the destination was scrolled into view",
                hint: "both ends of a drag must fit in the viewport together",
                details: ["target": .string(sourceSpec.target.description)])
        }
    }

    static func performDrag(
        _ state: ExecutionState,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        let source = try state.element(for: "mouseDrag")
        guard let destination = state.destinationElement, let from = state.clickPoint,
            let to = state.destinationPoint
        else {
            throw ABError(
                .actionFailed, "the drag source or destination has no viewport coordinates",
                hint: "an option of a select cannot be dragged or dropped on")
        }
        guard source.sessionID != destination.sessionID else {
            let gesture = DragGesture(from: from, to: to, sessionID: source.sessionID)
            // The HTML5 events need both ends in one document.
            let handles = source.frameID == destination.frameID
                ? try await dragHandles(source: source, destination: destination, on: page) : nil
            try await drag(gesture, handles: handles, deadline: deadline, on: page)
            return
        }
        // Two frames in different processes: the main frame routes each event to the frame under it.
        let gesture = DragGesture(
            from: try await PageInspector.mainViewportPoint(from: from, inSession: source.sessionID, on: page),
            to: try await PageInspector.mainViewportPoint(from: to, inSession: destination.sessionID, on: page),
            sessionID: page.mainSessionID)
        try await drag(gesture, handles: nil, deadline: deadline, on: page)
    }

    private static func dragHandles(
        source: BrowserPage.ResolvedElement,
        destination: BrowserPage.ResolvedElement,
        on page: isolated BrowserPage
    ) async throws(ABError) -> DragHandles? {
        let contextID = try await page.isolatedContextID(frameID: source.frameID, sessionID: source.sessionID)
        var objectIDs: [String] = []
        for element in [source, destination] {
            let resolved = try await page.sendAllowingRemoteFailure(
                "DOM.resolveNode",
                params: [
                    "backendNodeId": .number(Double(element.backendNodeID)),
                    "executionContextId": .number(Double(contextID))
                ],
                sessionID: source.sessionID)
            guard let objectID = resolved?["object"]?["objectId"]?.stringValue else { return nil }
            objectIDs.append(objectID)
        }
        return DragHandles(source: objectIDs[0], destination: objectIDs[1], sessionID: source.sessionID)
    }

    // MARK: - Gesture

    /// Runs the pointer drag. When `handles` name a draggable source, the browser's drag is intercepted and
    /// dropped on the destination with trusted drag events.
    static func drag(
        _ gesture: DragGesture,
        handles: DragHandles?,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        var intercept = false
        if let handles {
            let isDraggable = try await PageInspector.callElementFunction(
                handles.source, isDraggableScript, sessionID: handles.sessionID, on: page)
            intercept = isDraggable.boolValue == true
        }
        guard intercept else {
            try await pressAndMove(gesture, deadline: deadline, on: page)
            try await sendButton("mouseReleased", at: gesture.to, gesture: gesture, deadline: deadline, on: page)
            return
        }
        let sessionID = gesture.sessionID
        _ = try await page.send("Input.setInterceptDrags", params: ["enabled": true], sessionID: sessionID)
        page.interceptedDrag = nil
        do throws(ABError) {
            try await pressAndMove(gesture, deadline: deadline, on: page)
            let waitLimit = min(deadline, page.clock.now + .milliseconds(500))
            while page.interceptedDrag == nil, page.clock.now < waitLimit {
                await page.waitNextEvent(until: waitLimit)
            }
            if let data = page.interceptedDrag {
                for type in ["dragEnter", "dragOver", "drop"] {
                    let params: JSONValue = [
                        "type": .string(type), "x": .number(gesture.to.x), "y": .number(gesture.to.y), "data": data
                    ]
                    _ = try await page.sendWithDeadline(deadline, what: "drag input") {
                        try await page.send("Input.dispatchDragEvent", params: params, sessionID: sessionID)
                    }
                }
            }
            try await sendButton("mouseReleased", at: gesture.to, gesture: gesture, deadline: deadline, on: page)
        } catch {
            page.interceptedDrag = nil
            _ = try? await page.send("Input.setInterceptDrags", params: ["enabled": false], sessionID: sessionID)
            throw error
        }
        page.interceptedDrag = nil
        _ = try? await page.send("Input.setInterceptDrags", params: ["enabled": false], sessionID: sessionID)
    }

    private static func pressAndMove(
        _ gesture: DragGesture,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        try await movePointer(to: gesture.from, sessionID: gesture.sessionID, on: page)
        try await sendButton("mousePressed", at: gesture.from, gesture: gesture, deadline: deadline, on: page)
        for step in 1...dragMoveSteps {
            let progress = Double(step) / Double(dragMoveSteps)
            let point = TargetResolver.Point(
                x: gesture.from.x + (gesture.to.x - gesture.from.x) * progress,
                y: gesture.from.y + (gesture.to.y - gesture.from.y) * progress)
            let params: JSONValue = [
                "type": "mouseMoved", "x": .number(point.x), "y": .number(point.y), "button": "left", "buttons": 1
            ]
            let sessionID = gesture.sessionID
            _ = try await page.sendWithDeadline(deadline, what: "drag input") {
                try await page.send("Input.dispatchMouseEvent", params: params, sessionID: sessionID)
            }
        }
    }

    private static func sendButton(
        _ type: String,
        at point: TargetResolver.Point,
        gesture: DragGesture,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        let params: JSONValue = [
            "type": .string(type), "x": .number(point.x), "y": .number(point.y), "button": "left",
            "buttons": type == "mousePressed" ? 1 : 0, "clickCount": 1
        ]
        let sessionID = gesture.sessionID
        _ = try await page.sendWithDeadline(deadline, what: "drag input") {
            try await page.send("Input.dispatchMouseEvent", params: params, sessionID: sessionID)
        }
    }
}
