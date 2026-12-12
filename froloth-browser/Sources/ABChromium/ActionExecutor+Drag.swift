internal import ABCore

/// Dragging: a pointer drag for canvases, sliders and pointer-event libraries, and HTML5 drag-and-drop
/// events for `draggable` elements.
///
/// The HTML5 events are sent by a script, with one `DataTransfer` for the whole drag: `dragstart` and
/// `drag` on the source, `dragenter` and `dragover` on the destination, `drop` when `dragover` was
/// accepted (`dragleave` otherwise), and `dragend` on the source. While the pointer moves, a listener
/// cancels any `dragstart` the browser sends itself, so the page sees each event once and the browser
/// starts no drag session of its own.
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

    private static let draggableAncestor = """
        const draggableOf = (start) => {
          let node = start;
          while (node && node.nodeType === 1) {
            if (node.draggable === true || node.getAttribute('draggable') === 'true') return node;
            node = node.parentElement;
          }
          return null;
        };
        const release = () => {
          const state = globalThis.__abDrag;
          if (!state) return;
          removeEventListener('dragstart', state.block, true);
          clearTimeout(state.timer);
          globalThis.__abDrag = null;
        };
        """

    /// Returns false for a source that is not draggable. Otherwise cancels the browser's own `dragstart`
    /// until the drag is done, and for 15 seconds at most.
    private static let armScript = """
        function() {
          \(draggableAncestor)
          if (!draggableOf(this)) return false;
          release();
          const block = (event) => {
            if (!event.isTrusted) return;
            event.preventDefault();
            event.stopImmediatePropagation();
          };
          addEventListener('dragstart', block, true);
          globalThis.__abDrag = { block: block, timer: setTimeout(release, 15000) };
          return true;
        }
        """

    private static let disarmScript = """
        function() {
          \(draggableAncestor)
          release();
          return true;
        }
        """

    private static let synthesizeScript = """
        function(destination) {
          \(draggableAncestor)
          release();
          const source = draggableOf(this);
          if (!source || !source.isConnected) return { started: false, dropped: false };
          const center = (element) => {
            const box = element.getBoundingClientRect();
            return { clientX: box.left + box.width / 2, clientY: box.top + box.height / 2 };
          };
          const data = new DataTransfer();
          const fire = (element, type, cancelable, point) => element.dispatchEvent(new DragEvent(type, {
            bubbles: true, cancelable: cancelable, composed: true, view: window, dataTransfer: data,
            clientX: point.clientX, clientY: point.clientY
          }));
          const from = center(source);
          if (!fire(source, 'dragstart', true, from)) return { started: false, dropped: false };
          fire(source, 'drag', true, from);
          let dropped = false;
          let end = from;
          if (destination && destination.isConnected) {
            end = center(destination);
            fire(destination, 'dragenter', true, end);
            if (!fire(destination, 'dragover', true, end)) {
              fire(destination, 'drop', true, end);
              dropped = true;
            } else {
              fire(destination, 'dragleave', false, end);
            }
          }
          fire(source, 'dragend', false, end);
          return { started: true, dropped: dropped };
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

    /// Runs the pointer drag and, when `handles` name a draggable source, the HTML5 events after it.
    static func drag(
        _ gesture: DragGesture,
        handles: DragHandles?,
        deadline: ContinuousClock.Instant,
        on page: isolated BrowserPage
    ) async throws(ABError) {
        var armed: DragHandles?
        if let handles {
            let isDraggable = try await PageInspector.callElementFunction(
                handles.source, armScript, sessionID: handles.sessionID, on: page)
            armed = isDraggable.boolValue == true ? handles : nil
        }
        do throws(ABError) {
            try await dispatchPointerDrag(gesture, deadline: deadline, on: page)
        } catch {
            if let armed {
                _ = try? await PageInspector.callElementFunction(
                    armed.source, disarmScript, sessionID: armed.sessionID, on: page)
            }
            throw error
        }
        guard let armed else { return }
        _ = try await PageInspector.callElementFunction(
            armed.source, synthesizeScript, arguments: [.string(armed.destination)], objectIDArguments: true,
            sessionID: armed.sessionID, on: page)
    }

    private static func dispatchPointerDrag(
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
        try await sendButton("mouseReleased", at: gesture.to, gesture: gesture, deadline: deadline, on: page)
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
