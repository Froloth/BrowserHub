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

    static func collect(on page: isolated BrowserPage) async throws(ABError) -> (raw: RawSnapshot, url: String, title: String) {
        let deadline = page.clock.now + .seconds(5)
        await page.waitForPendingOOPIFs(until: deadline)

        var descriptors: [FrameDescriptor] = []
        var framesByID: [String: (sessionID: String, document: FrameDocument)] = [:]
        var updatedDocs: [String: FrameDocument] = [:]
        var updatedSessions: [String: String] = [:]
        var oopifRootFrames: [String: String] = [:]

        let mainTree = try await page.send("Page.getFrameTree", sessionID: page.mainSessionID)
        if let rootTree = mainTree["frameTree"] {
            collectTree(
                rootTree, sessionID: page.mainSessionID, parentSessionID: nil, parentFrameID: nil,
                isSessionRoot: true, into: &descriptors, framesByID: &framesByID,
                updatedDocs: &updatedDocs, updatedSessions: &updatedSessions)
        }

        for (oopifSID, info) in page.oopifTargets {
            guard let childTreeResponse = try await page.sendAllowingRemoteFailure(
                "Page.getFrameTree", sessionID: oopifSID),
                let rootTree = childTreeResponse["frameTree"]
            else { continue }
            if let rootID = rootTree["frame"]?["id"]?.stringValue {
                oopifRootFrames[oopifSID] = rootID
            }
            collectTree(
                rootTree, sessionID: oopifSID, parentSessionID: info.parentSessionID,
                parentFrameID: info.parentFrameID, isSessionRoot: true, into: &descriptors,
                framesByID: &framesByID, updatedDocs: &updatedDocs, updatedSessions: &updatedSessions)
        }

        page.updateFrameRegistry(
            documents: updatedDocs, sessions: updatedSessions, oopifRootFrames: oopifRootFrames)

        let summary = try await page.readPageSummary()
        guard let mainDescriptor = descriptors.first else {
            throw ABError(.engineError, "no main frame found for snapshot")
        }

        let mainFrame = try await collectFrame(mainDescriptor, owner: nil, on: page)
        var childFrames: [RawFrame] = []
        for descriptor in descriptors.dropFirst() {
            guard let parentSessionID = descriptor.parentSessionID,
                let parentFrameID = descriptor.parentFrameID,
                let parentDoc = framesByID[parentFrameID]?.document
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

        return (RawSnapshot(main: mainFrame, childFrames: childFrames), summary.url, summary.title)
    }

    private static func collectTree(
        _ node: JSONValue,
        sessionID: String,
        parentSessionID: String?,
        parentFrameID: String?,
        isSessionRoot: Bool,
        into descriptors: inout [FrameDescriptor],
        framesByID: inout [String: (sessionID: String, document: FrameDocument)],
        updatedDocs: inout [String: FrameDocument],
        updatedSessions: inout [String: String]
    ) {
        guard let frame = node["frame"],
            let fid = frame["id"]?.stringValue,
            let loaderID = frame["loaderId"]?.stringValue
        else { return }
        let doc = FrameDocument(frameID: fid, loaderID: loaderID)
        descriptors.append(
            FrameDescriptor(
                document: doc, sessionID: sessionID, parentSessionID: parentSessionID,
                parentFrameID: parentFrameID, isSessionRoot: isSessionRoot))
        framesByID[fid] = (sessionID: sessionID, document: doc)
        updatedDocs[fid] = doc
        updatedSessions[fid] = sessionID

        for child in node["childFrames"]?.arrayValue ?? [] {
            collectTree(
                child, sessionID: sessionID, parentSessionID: sessionID, parentFrameID: fid,
                isSessionRoot: false, into: &descriptors, framesByID: &framesByID,
                updatedDocs: &updatedDocs, updatedSessions: &updatedSessions)
        }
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
            guard let id = raw["nodeId"]?.stringValue else { continue }
            let role = mappedRole(raw["role"]?["value"]?.stringValue ?? "")
            let isIgnored = raw["ignored"]?.boolValue ?? false
            let name = raw["name"]?["value"]?.stringValue ?? ""
            let value = scalarText(raw["value"]?["value"])
            let backendNodeID = raw["backendDOMNodeId"]?.intValue
            let childIDs = (raw["childIds"]?.arrayValue ?? []).compactMap(\.stringValue)
            var properties: [String: String] = [:]
            for prop in raw["properties"]?.arrayValue ?? [] {
                guard let propName = prop["name"]?.stringValue,
                    let propValue = scalarText(prop["value"]?["value"])
                else { continue }
                properties[propName] = propValue
            }

            let slot = nodes.count
            nodes.append(
                RawAXNode(
                    id: id,
                    role: role,
                    name: name,
                    value: value,
                    backendNodeID: backendNodeID,
                    isIgnored: isIgnored,
                    isProtected: false,
                    properties: properties,
                    childIDs: childIDs
                )
            )
            if !isIgnored, role == "textbox" || role == "searchbox", let backendNodeID {
                passwordCandidates.append((slot, backendNodeID))
            }
        }

        // Accessibility.getFullAXTree does not indicate password inputs; inspect DOM attributes fail-closed.
        for (slot, backendNodeID) in passwordCandidates {
            if try await page.passwordElementState(backendNodeID: backendNodeID, sessionID: descriptor.sessionID) != .notPassword {
                nodes[slot].isProtected = true
            }
        }

        let rootID = nodes.first?.id ?? ""
        return RawFrame(document: descriptor.document, owner: owner, rootID: rootID, nodes: nodes)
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
