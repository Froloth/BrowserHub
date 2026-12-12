internal import ABCore

/// Resolves `text=` and `role=` targets.
///
/// The engine's own accessibility query matches only whole names and reports text runs as DOM text nodes,
/// so both selector kinds are matched against a fresh full snapshot of every frame instead. Collecting it
/// does not touch the tab's refs.
enum SelectorResolver {
    private static let elementScript = """
        function() {
          const element = this.nodeType === 3 ? (this.parentElement || this.getRootNode()?.host || null) : this;
          return element && element.nodeType === 1 && element.isConnected === true ? element : null;
        }
        """

    static func matches(_ target: ActionTarget, on page: isolated BrowserPage) async throws(ABError) -> [SnapshotNode] {
        let collected = try await SnapshotCollector.collect(on: page)
        let nodes = SnapshotNormalizer.normalize(collected.raw, options: SnapshotOptions(mode: .full, maxNameLength: 0))
        return SelectorMatcher.matchingNodes(for: target, in: nodes)
    }

    /// Number of matches of a `text=` or `role=` target, as `get count` reports it.
    static func count(_ target: ActionTarget?, on page: isolated BrowserPage) async throws(ABError) -> JSONValue {
        if let target {
            switch target {
            case .text, .role:
                return .number(Double(try await matches(target, on: page).count))
            case .css, .elementRef:
                break
            }
        }
        throw ABError(.invalidArguments, "getting count requires a css=, text=, or role= selector")
    }

    /// The first match in document order, as a connected element. A text match resolves to the element
    /// that holds the text.
    static func resolveFirst(
        _ target: ActionTarget,
        on page: isolated BrowserPage
    ) async throws(ABError) -> BrowserPage.ResolvedElement? {
        guard let key = try await matches(target, on: page).first?.key,
            page.frameDocuments[key.document.frameID] == key.document,
            let sessionID = page.frameSessions[key.document.frameID],
            let resolved = try await page.sendAllowingRemoteFailure(
                "DOM.resolveNode", params: ["backendNodeId": .number(Double(key.backendNodeID))], sessionID: sessionID),
            let nodeObjectID = resolved["object"]?["objectId"]?.stringValue,
            let element = try await page.sendAllowingRemoteFailure(
                "Runtime.callFunctionOn",
                params: ["objectId": .string(nodeObjectID), "functionDeclaration": .string(elementScript)],
                sessionID: sessionID),
            let objectID = element["result"]?["objectId"]?.stringValue,
            let described = try await page.sendAllowingRemoteFailure(
                "DOM.describeNode", params: ["objectId": .string(objectID)], sessionID: sessionID),
            let backendNodeID = described["node"]?["backendNodeId"]?.intValue
        else {
            return nil
        }
        return BrowserPage.ResolvedElement(
            backendNodeID: backendNodeID, objectID: objectID, sessionID: sessionID, frameID: key.document.frameID)
    }
}
