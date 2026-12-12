internal import ABCDP
internal import ABCore

/// Marks which accessibility nodes are visible in the main viewport, for `snapshot --viewport`.
///
/// Per frame, every node is resolved in the frame's isolated world and one script measures all of them:
/// the node's client rect, clipped by every ancestor with `overflow` other than `visible` (crossing shadow
/// roots to their hosts) unless a `position: fixed` element on the way escapes those ancestors, and by the
/// frame's own viewport. An element with `visibility: hidden` or `collapse`, and text inside one, is not
/// visible. Child frames are then placed in the main viewport through their owner elements.
enum ViewportCollector {
    /// A rectangle as left, top, right, bottom in CSS pixels.
    struct Box: Equatable {
        var left: Double
        var top: Double
        var right: Double
        var bottom: Double

        func meeting(_ other: Self) -> Self? {
            let result = Self(
                left: max(left, other.left), top: max(top, other.top),
                right: min(right, other.right), bottom: min(bottom, other.bottom))
            return result.right > result.left && result.bottom > result.top ? result : nil
        }

        func offset(x: Double, y: Double) -> Self {
            Self(left: left + x, top: top + y, right: right + x, bottom: bottom + y)
        }

        /// Reads `[x, y, width, height]`.
        init?(_ value: JSONValue?) {
            guard let parts = value?.arrayValue, parts.count == 4 else { return nil }
            let numbers = parts.compactMap(Self.number)
            guard numbers.count == 4 else { return nil }
            self.init(
                left: numbers[0], top: numbers[1], right: numbers[0] + numbers[2], bottom: numbers[1] + numbers[3])
        }

        init(left: Double, top: Double, right: Double, bottom: Double) {
            self.left = left
            self.top = top
            self.right = right
            self.bottom = bottom
        }

        static func number(_ value: JSONValue) -> Double? {
            guard case .number(let number) = value else { return nil }
            return number
        }
    }

    /// Where a frame's viewport starts in main-viewport coordinates, and the part of the main viewport the
    /// frame can show. A nil `visible` means none of the frame is on screen.
    struct FrameView {
        var originX: Double
        var originY: Double
        var visible: Box?
    }

    private static let objectGroup = "ab-viewport"
    private static let resolveBatchSize = 128
    private static let measureBatchSize = 1_000

    /// Measures `nodes` in their frame. Each result is `[x, y, width, height]` in the frame's viewport, or
    /// null when the node is disconnected, hidden by `visibility`, has no box, or is clipped away completely.
    private static let measureScript = """
        function(...nodes) {
          const view = [0, 0, window.innerWidth, window.innerHeight];
          const meet = (a, b) => (a && b) ? [Math.max(a[0], b[0]), Math.max(a[1], b[1]),
            Math.min(a[2], b[2]), Math.min(a[3], b[3])] : null;
          const parentOf = (e) => e.parentElement || e.getRootNode()?.host || null;
          const isFixed = (e) => getComputedStyle(e).position === 'fixed';
          const clips = (e) => {
            if (e === e.ownerDocument.body || e === e.ownerDocument.documentElement) return false;
            const s = getComputedStyle(e);
            return /(auto|scroll|hidden|clip)/.test(s.overflowX + ' ' + s.overflowY);
          };
          const inherited = new Map();
          const clipFor = (e) => {
            if (!e) return view;
            if (inherited.has(e)) return inherited.get(e);
            const base = isFixed(e) ? view : clipFor(parentOf(e));
            const r = e.getBoundingClientRect();
            const result = clips(e) ? meet(base, [r.left, r.top, r.right, r.bottom]) : base;
            inherited.set(e, result);
            return result;
          };
          const isHidden = (e) => ['hidden', 'collapse'].includes(getComputedStyle(e).visibility);
          const visible = (n) => {
            if (!n || !n.isConnected) return null;
            const styled = n.nodeType === 3 ? (n.parentElement || n.getRootNode()?.host || null)
              : (n.nodeType === 1 ? n : null);
            if (styled && isHidden(styled)) return null;
            let r = null;
            let base = null;
            if (n.nodeType === 3) {
              const range = n.ownerDocument.createRange();
              range.selectNodeContents(n);
              r = range.getBoundingClientRect();
              base = clipFor(n.parentElement || n.getRootNode()?.host || null);
            } else if (n.nodeType === 1) {
              r = n.getBoundingClientRect();
              base = isFixed(n) ? view : clipFor(parentOf(n));
            }
            if (!r || (r.width === 0 && r.height === 0)) return null;
            const b = meet(base, [r.left, r.top, Math.max(r.right, r.left + 1), Math.max(r.bottom, r.top + 1)]);
            return (b && b[2] > b[0] && b[3] > b[1]) ? [b[0], b[1], b[2] - b[0], b[3] - b[1]] : null;
          };
          return nodes.map((n) => { try { return visible(n); } catch (e) { return null; } });
        }
        """

    static func annotate(_ raw: RawSnapshot, on page: isolated BrowserPage) async throws(ABError) -> RawSnapshot {
        var views = [raw.main.document.frameID: try await mainView(on: page)]
        var pending = raw.childFrames
        var progressed = true
        while progressed, !pending.isEmpty {
            progressed = false
            for frame in pending {
                guard let owner = frame.owner, let parent = views[owner.document.frameID] else { continue }
                views[frame.document.frameID] = await childView(owner: owner, parent: parent, on: page)
                progressed = true
            }
            pending.removeAll { views[$0.document.frameID] != nil }
        }
        var result = raw
        if let view = views[raw.main.document.frameID] {
            result.main = await annotate(raw.main, view: view, on: page)
        }
        for index in result.childFrames.indices {
            if let view = views[result.childFrames[index].document.frameID] {
                result.childFrames[index] = await annotate(result.childFrames[index], view: view, on: page)
            }
        }
        return result
    }

    private static func mainView(on page: isolated BrowserPage) async throws(ABError) -> FrameView {
        let metrics = try await page.send("Page.getLayoutMetrics", sessionID: page.mainSessionID)
        let visual = metrics["cssVisualViewport"]
        let layout = metrics["cssLayoutViewport"]
        let left = visual?["offsetX"].flatMap(Box.number) ?? 0
        let top = visual?["offsetY"].flatMap(Box.number) ?? 0
        let width = (visual?["clientWidth"] ?? layout?["clientWidth"]).flatMap(Box.number) ?? 0
        let height = (visual?["clientHeight"] ?? layout?["clientHeight"]).flatMap(Box.number) ?? 0
        let box = Box(left: left, top: top, right: left + width, bottom: top + height)
        return FrameView(originX: 0, originY: 0, visible: box.meeting(box))
    }

    /// Places a child frame through its owner element in the parent frame.
    private static func childView(owner: NodeKey, parent: FrameView, on page: isolated BrowserPage) async -> FrameView {
        let hidden = FrameView(originX: parent.originX, originY: parent.originY, visible: nil)
        guard let parentVisible = parent.visible,
            let sessionID = page.frameSessions[owner.document.frameID],
            let box = try? await page.sendAllowingRemoteFailure(
                "DOM.getBoxModel", params: ["backendNodeId": .number(Double(owner.backendNodeID))],
                sessionID: sessionID),
            let content = box["model"]?["content"]?.arrayValue, content.count >= 2,
            let contentX = Box.number(content[0]), let contentY = Box.number(content[1])
        else { return hidden }
        let measured = await measure(
            [owner.backendNodeID], frameID: owner.document.frameID, sessionID: sessionID, on: page)
        let ownerBox = measured.first.flatMap { Box($0) }?.offset(x: parent.originX, y: parent.originY)
        return FrameView(
            originX: parent.originX + contentX,
            originY: parent.originY + contentY,
            visible: ownerBox.flatMap { $0.meeting(parentVisible) })
    }

    private static func annotate(_ frame: RawFrame, view: FrameView, on page: isolated BrowserPage) async -> RawFrame {
        let candidates = frame.nodes.indices.filter { index in
            !frame.nodes[index].isIgnored && frame.nodes[index].backendNodeID != nil
        }
        var result = frame
        guard let visible = view.visible, let sessionID = page.frameSessions[frame.document.frameID] else {
            for index in candidates where view.visible == nil {
                result.nodes[index].inViewport = false
            }
            return result
        }
        let backendIDs = candidates.compactMap { frame.nodes[$0].backendNodeID }
        let measured = await measure(backendIDs, frameID: frame.document.frameID, sessionID: sessionID, on: page)
        // A node that can no longer be resolved is gone from the page, so it is not in the viewport either.
        for (index, value) in zip(candidates, measured) {
            let box = Box(value)?.offset(x: view.originX, y: view.originY)
            result.nodes[index].inViewport = box.flatMap { $0.meeting(visible) } != nil
        }
        return result
    }

    /// Measures nodes of one frame. An entry is nil when the node could not be resolved, `.null` when the
    /// node is not visible, and a rectangle otherwise.
    private static func measure(
        _ backendIDs: [Int],
        frameID: String,
        sessionID: String,
        on page: isolated BrowserPage
    ) async -> [JSONValue?] {
        guard !backendIDs.isEmpty,
            let contextID = try? await page.isolatedContextID(frameID: frameID, sessionID: sessionID)
        else { return Array(repeating: nil, count: backendIDs.count) }
        let objectIDs = await resolve(backendIDs, contextID: contextID, sessionID: sessionID, on: page)
        var results = [JSONValue?](repeating: nil, count: backendIDs.count)
        let resolved = objectIDs.indices.filter { objectIDs[$0] != nil }
        for start in stride(from: 0, to: resolved.count, by: measureBatchSize) {
            let batch = Array(resolved[start..<min(start + measureBatchSize, resolved.count)])
            let arguments = batch.compactMap { objectIDs[$0] }.map { JSONValue.object(["objectId": .string($0)]) }
            let response = try? await page.send(
                "Runtime.callFunctionOn",
                params: [
                    "functionDeclaration": .string(measureScript), "executionContextId": .number(Double(contextID)),
                    "arguments": .array(arguments), "returnByValue": true
                ],
                sessionID: sessionID)
            let values = response?["result"]?["value"]?.arrayValue ?? []
            for (slot, value) in zip(batch, values) {
                results[slot] = value
            }
        }
        _ = try? await page.send("Runtime.releaseObjectGroup", params: ["objectGroup": .string(objectGroup)],
                                 sessionID: sessionID)
        return results
    }

    /// Resolves nodes to remote objects, many requests at a time.
    private static func resolve(
        _ backendIDs: [Int],
        contextID: Int,
        sessionID: String,
        on page: isolated BrowserPage
    ) async -> [String?] {
        let connection = page.connection
        var objectIDs = [String?](repeating: nil, count: backendIDs.count)
        for start in stride(from: 0, to: backendIDs.count, by: resolveBatchSize) {
            let range = start..<min(start + resolveBatchSize, backendIDs.count)
            await withTaskGroup(of: (Int, String?).self) { group in
                for index in range {
                    let params: JSONValue = [
                        "backendNodeId": .number(Double(backendIDs[index])),
                        "executionContextId": .number(Double(contextID)), "objectGroup": .string(objectGroup)
                    ]
                    group.addTask {
                        let response = try? await connection.send(
                            "DOM.resolveNode", params: params, sessionID: sessionID)
                        return (index, response?["object"]?["objectId"]?.stringValue)
                    }
                }
                for await (index, objectID) in group {
                    objectIDs[index] = objectID
                }
            }
        }
        return objectIDs
    }
}
