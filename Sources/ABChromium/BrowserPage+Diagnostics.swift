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

// MARK: - Selectors that outlive a ref

/// What `semanticFallbacks` read of an element: its role and name in the accessibility tree are not part
/// of it, only attributes a page author wrote and the visible text of a button or a link.
private struct ElementTraits {
    var tag: String
    var role: String
    var label: String
    var text: String
    /// CSS selectors that match only this element in its document, most stable first.
    var uniqueSelectors: [String]

    init(_ value: JSONValue) {
        tag = value["tag"]?.stringValue ?? ""
        role = value["role"]?.stringValue ?? ""
        label = value["label"]?.stringValue ?? ""
        text = value["text"]?.stringValue ?? ""
        uniqueSelectors = (value["css"]?.arrayValue ?? []).compactMap(\.stringValue)
    }
}

extension BrowserPage {
    /// The most selectors a recorded step keeps for one ref.
    static let maxSemanticFallbacks = 3

    /// Selectors for the element an `@eN` ref names, read while the ref still resolves. A ref is a
    /// position in one snapshot, so a recording that kept only the ref would replay against whatever has
    /// that number later. Empty for any other target, and when the page cannot be read.
    ///
    /// Only attributes and the visible text of a button or a link are read: never the value of a field.
    /// Each selector matched exactly this element when it was read. A CSS selector is kept only for an
    /// element of the main frame, because `css=` targets are looked up there.
    public func semanticFallbacks(for target: ActionTarget) async -> [ActionTarget] {
        guard case .elementRef = target else { return [] }
        do {
            try await ensureAttached()
            guard let element = try await TargetResolver.resolveOnce(target, expectedGeneration: nil, on: self)
            else { return [] }
            let traits = ElementTraits(
                try await PageInspector.callElementFunction(
                    element.objectID, Self.elementTraitsScript, sessionID: element.sessionID, on: self))
            let nodes = SnapshotNormalizer.normalize(
                try await SnapshotCollector.collect(on: self).raw,
                options: SnapshotOptions(mode: .full, maxNameLength: 0))
            let candidates = Self.fallbackCandidates(traits, inMainFrame: element.frameID == mainFrameID)
            let kept = candidates.filter { candidate in
                Self.matchesOnlyTheElement(candidate, backendNodeID: element.backendNodeID, in: nodes)
            }
            return Array(kept.prefix(Self.maxSemanticFallbacks))
        } catch {
            return []
        }
    }

    /// The selectors worth trying, most stable first: a test id and an id, the role with its name, the
    /// visible text, then the other unique attributes. Each one is kept in the form it parses back from.
    private static func fallbackCandidates(_ traits: ElementTraits, inMainFrame: Bool) -> [ActionTarget] {
        let css = inMainFrame ? traits.uniqueSelectors.map(ActionTarget.css) : []
        var candidates = Array(css.prefix(2))
        let name = traits.label.isEmpty ? traits.text : traits.label
        if let role = semanticRole(traits), !name.isEmpty {
            candidates.append(.role(RoleSelector(role: role, name: name, exact: true)))
        }
        if !traits.text.isEmpty {
            candidates.append(.text(TextSelector(query: traits.text, exact: true)))
        }
        candidates.append(contentsOf: css.dropFirst(2))
        var seen: Set<ActionTarget> = []
        return candidates
            .compactMap { try? ActionTarget(parsing: $0.description) }
            .filter { seen.insert($0).inserted }
    }

    /// The explicit role, or the role a button or a link has without one.
    private static func semanticRole(_ traits: ElementTraits) -> String? {
        if !traits.role.isEmpty {
            return traits.role.allSatisfy(\.isLetter) ? traits.role.lowercased() : nil
        }
        switch traits.tag {
        case "button": return "button"
        case "a": return "link"
        default: return nil
        }
    }

    /// A CSS selector was checked in the page. A `role=` or `text=` selector must match one node of the
    /// snapshot, and a `role=` match must be the element itself.
    private static func matchesOnlyTheElement(
        _ candidate: ActionTarget, backendNodeID: Int, in nodes: [SnapshotNode]
    ) -> Bool {
        switch candidate {
        case .css:
            return true
        case .role:
            let matches = SelectorMatcher.matchingNodes(for: candidate, in: nodes)
            return matches.count == 1 && matches.first?.key?.backendNodeID == backendNodeID
        case .text:
            return SelectorMatcher.matchingNodes(for: candidate, in: nodes).count == 1
        case .elementRef:
            return false
        }
    }

    /// Reads the tag, the explicit role, `aria-label`, the visible text of a button or a link, and the
    /// attribute selectors that match this element alone. It reads no `value`.
    private static let elementTraitsScript = #"""
        function() {
          const tag = (this.tagName || '').toLowerCase();
          const attribute = (name) => {
            const value = this.getAttribute ? this.getAttribute(name) : null;
            return typeof value === 'string' ? value.trim() : '';
          };
          const quote = (value) => '"' + value.replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"';
          const plain = (value) => value.length > 0 && value.length <= 80 && !/[\r\n]/.test(value);
          const root = this.ownerDocument;
          const css = [];
          const keep = (selector) => {
            try {
              if (root.querySelectorAll(selector).length === 1) css.push(selector);
            } catch (error) {}
          };
          const testID = attribute('data-testid');
          if (plain(testID)) keep('[data-testid=' + quote(testID) + ']');
          const id = attribute('id');
          if (plain(id)) keep('#' + CSS.escape(id));
          for (const name of ['name', 'aria-label', 'placeholder']) {
            const value = attribute(name);
            if (plain(value)) keep(tag + '[' + name + '=' + quote(value) + ']');
          }
          const role = attribute('role');
          const isLabelled = tag === 'button' || tag === 'a' || role === 'button' || role === 'link';
          const visible = isLabelled ? (this.innerText || '').replace(/\s+/g, ' ').trim() : '';
          return {
            tag: tag,
            role: role,
            label: attribute('aria-label').replace(/\s+/g, ' ').slice(0, 80),
            text: visible.length <= 80 ? visible : '',
            css: css
          };
        }
        """#
}
