public import ABCore

/// Checks that decide what an action recording may keep.
extension BrowserPage {
    /// True unless `target` resolves to an element that is certainly not a password input.
    ///
    /// Fail-closed: a target that no longer resolves, a describe that fails, or a label whose control,
    /// or the focused element, is a password input all count as protected.
    public func isProtectedTarget(_ target: ActionTarget) async -> Bool {
        do {
            try await ensureAttached()
            guard let element = try await TargetResolver.resolveOnce(target, expectedGeneration: nil, on: self)
            else { return true }
            let state = try await passwordElementState(
                backendNodeID: element.backendNodeID, sessionID: element.sessionID)
            guard state == .notPassword else { return true }
            let related = try await PageInspector.callElementFunction(
                element.objectID, Self.relatedPasswordScript, sessionID: element.sessionID, on: self)
            return related.boolValue != false
        } catch {
            return true
        }
    }

    /// True when the element's label control or the focused element is a password input.
    private static let relatedPasswordScript = """
        function() {
          const isPassword = (node) => !!node && node.tagName === 'INPUT'
            && String(node.type).toLowerCase() === 'password';
          const root = this.getRootNode ? this.getRootNode() : document;
          return isPassword(this.control) || isPassword(root.activeElement) || isPassword(document.activeElement);
        }
        """
}
