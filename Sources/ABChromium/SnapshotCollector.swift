internal import ABCDP
internal import ABCore

/// Collects the accessibility trees of every frame in a tab into a `RawSnapshot`.
enum SnapshotCollector {
    private struct FrameDescriptor {
        var document: FrameDocument
        var sessionID: String
        var parentSessionID: String?
        var parentFrameID: String?
        var isSessionRoot: Bool
    }

    /// Accumulates frame descriptors and registry updates while walking `Page.getFrameTree` responses.
    private struct TreeWalkState {
        var descriptors: [FrameDescriptor] = []
        var documentsByFrameID: [String: FrameDocument] = [:]
        var updatedDocs: [String: FrameDocument] = [:]
        var updatedSessions: [String: String] = [:]
        var oopifRootFrames: [String: String] = [:]

        mutating func walk(
            _ node: JSONValue,
            sessionID: String,
            parentSessionID: String?,
            parentFrameID: String?,
            isSessionRoot: Bool
        ) {
            guard let frame = node["frame"],
                let fid = frame["id"]?.stringValue,
                let loaderID = frame["loaderId"]?.stringValue
            else { return }
            let doc = FrameDocument(frameID: fid, loaderID: loaderID)
            descriptors.append(
                FrameDescriptor(
                    document: doc,
                    sessionID: sessionID,
                    parentSessionID: parentSessionID,
                    parentFrameID: parentFrameID,
                    isSessionRoot: isSessionRoot
                )
            )
            documentsByFrameID[fid] = doc
            updatedDocs[fid] = doc
            updatedSessions[fid] = sessionID

            for child in node["childFrames"]?.arrayValue ?? [] {
                walk(child, sessionID: sessionID, parentSessionID: sessionID, parentFrameID: fid, isSessionRoot: false)
            }
        }
    }

    /// Reads every frame's tree. With `collectViewport` each node also gets `inViewport`; without it no
    /// extra engine call is made.
    static func collect(
        on page: isolated BrowserPage,
        collectViewport: Bool = false
    ) async throws(ABError) -> CollectedRawSnapshot {
        let deadline = page.clock.now + .seconds(5)
        await page.waitForPendingOOPIFs(until: deadline)

        let state = try await walkFrameTrees(on: page)
        page.updateFrameRegistry(
            documents: state.updatedDocs, sessions: state.updatedSessions, oopifRootFrames: state.oopifRootFrames)

        let summary = await page.readPageSummary()
        guard let mainDescriptor = state.descriptors.first else {
            throw ABError(.engineError, "no main frame found for snapshot")
        }

        let mainFrame = try await collectFrame(mainDescriptor, owner: nil, on: page)
        let childFrames = try await collectChildFrames(state, on: page)
        var raw = RawSnapshot(main: mainFrame, childFrames: childFrames)
        if collectViewport {
            raw = try await ViewportCollector.annotate(raw, on: page)
        }
        return CollectedRawSnapshot(
            raw: raw,
            url: summary.url,
            title: summary.title
        )
    }

    private static func walkFrameTrees(on page: isolated BrowserPage) async throws(ABError) -> TreeWalkState {
        var state = TreeWalkState()
        let mainTree = try await page.send("Page.getFrameTree", sessionID: page.mainSessionID)
        if let rootTree = mainTree["frameTree"] {
            state.walk(
                rootTree, sessionID: page.mainSessionID, parentSessionID: nil, parentFrameID: nil, isSessionRoot: true)
        }

        for (oopifSID, info) in page.oopifTargets {
            guard let childTreeResponse = try await page.sendAllowingRemoteFailure(
                "Page.getFrameTree", sessionID: oopifSID),
                let rootTree = childTreeResponse["frameTree"]
            else { continue }
            if let rootID = rootTree["frame"]?["id"]?.stringValue {
                state.oopifRootFrames[oopifSID] = rootID
            }
            state.walk(
                rootTree,
                sessionID: oopifSID,
                parentSessionID: info.parentSessionID,
                parentFrameID: info.parentFrameID,
                isSessionRoot: true
            )
        }
        return state
    }

    private static func collectChildFrames(
        _ state: TreeWalkState,
        on page: isolated BrowserPage
    ) async throws(ABError) -> [RawFrame] {
        var childFrames: [RawFrame] = []
        for descriptor in state.descriptors.dropFirst() {
            guard let parentSessionID = descriptor.parentSessionID,
                let parentFrameID = descriptor.parentFrameID,
                let parentDoc = state.documentsByFrameID[parentFrameID]
            else { continue }
            guard let ownerResult = try await page.sendAllowingRemoteFailure(
                "DOM.getFrameOwner",
                params: ["frameId": .string(descriptor.document.frameID)],
                sessionID: parentSessionID
            ),
                let ownerBackendID = ownerResult["backendNodeId"]?.intValue
            else { continue }
            let owner = NodeKey(document: parentDoc, backendNodeID: ownerBackendID)
            childFrames.append(try await collectFrame(descriptor, owner: owner, on: page))
        }
        return childFrames
    }

    private static func collectFrame(
        _ descriptor: FrameDescriptor,
        owner: NodeKey?,
        on page: isolated BrowserPage
    ) async throws(ABError) -> RawFrame {
        let params: JSONValue? = descriptor.isSessionRoot ? nil : ["frameId": .string(descriptor.document.frameID)]
        let response = try await page.send(
            "Accessibility.getFullAXTree", params: params, sessionID: descriptor.sessionID)
        let rawNodes = response["nodes"]?.arrayValue ?? []
        var nodes: [RawAXNode] = []
        nodes.reserveCapacity(rawNodes.count)
        var passwordCandidates: [(index: Int, backendNodeID: Int)] = []

        for raw in rawNodes {
            guard let node = parseNode(raw) else { continue }
            let slot = nodes.count
            nodes.append(node)
            let isTextField = node.role == "textbox" || node.role == "searchbox"
            if !node.isIgnored, isTextField, let backendNodeID = node.backendNodeID {
                passwordCandidates.append((slot, backendNodeID))
            }
        }

        // Accessibility.getFullAXTree does not indicate password inputs; inspect DOM attributes fail-closed.
        for (slot, backendNodeID) in passwordCandidates {
            let state = try await page.passwordElementState(
                backendNodeID: backendNodeID, sessionID: descriptor.sessionID)
            nodes[slot].isProtected = state != .notPassword
        }

        let rootID = nodes.first?.id ?? ""
        return RawFrame(document: descriptor.document, owner: owner, rootID: rootID, nodes: nodes)
    }

    private static func parseNode(_ raw: JSONValue) -> RawAXNode? {
        guard let id = raw["nodeId"]?.stringValue else { return nil }
        var properties: [String: String] = [:]
        for prop in raw["properties"]?.arrayValue ?? [] {
            guard let propName = prop["name"]?.stringValue,
                let propValue = scalarText(prop["value"]?["value"])
            else { continue }
            properties[propName] = propValue
        }
        return RawAXNode(
            id: id,
            role: mappedRole(raw["role"]?["value"]?.stringValue ?? ""),
            name: raw["name"]?["value"]?.stringValue ?? "",
            value: scalarText(raw["value"]?["value"]),
            backendNodeID: raw["backendDOMNodeId"]?.intValue,
            isIgnored: raw["ignored"]?.boolValue ?? false,
            isProtected: false,
            properties: properties,
            childIDs: (raw["childIds"]?.arrayValue ?? []).compactMap(\.stringValue)
        )
    }

    private static func mappedRole(_ raw: String) -> String {
        switch raw.lowercased() {
        case "rootwebarea", "webarea": AXRole.document
        case "statictext": AXRole.text
        case let other: other
        }
    }

    private static func scalarText(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        switch value {
        case .string(let text): return text
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let number):
            if let integer = Int64(exactly: number) { return String(integer) }
            return String(number)
        case .null, .array, .object: return nil
        }
    }
}
