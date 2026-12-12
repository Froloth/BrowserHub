import ABClient
import ABCore
import ABProtocol

/// An `@eN` target of a recorded step and the selectors that were read from its element.
struct ReplayRefSlot: Sendable, Equatable {
    /// The params key the target sits under: `target`, `source`, or `destination`.
    var key: String
    var fallbacks: [ActionTarget]
}

/// Decides, just before a replayed step runs, what each `@eN` target of the step names now.
///
/// A ref is a position in one snapshot. The page of a replay may number its elements differently, so a
/// recorded selector that still matches is used in place of the ref. The ref itself is used, after a
/// fresh snapshot, only when no recorded selector matches anything.
enum ReplayResolver {
    /// How long a step waits for one of its selectors to match, for a page that is still loading.
    static let settleWait: Duration = .milliseconds(1500)
    static let pollInterval: Duration = .milliseconds(150)

    /// The params to send and what the step still needs.
    struct Resolved: Sendable {
        var params: JSONValue
        /// True when a target is still an `@eN` ref, which only exists after a snapshot.
        var needsSnapshot: Bool
        /// Targets that a recorded selector replaced.
        var replacedRefs: Int
    }

    /// The selector to use, given how many elements each one matches, in recorded order: the first that
    /// matches exactly one element, else the first that matches any. Nil when none matches.
    static func choose(_ counts: [Int]) -> Int? {
        counts.firstIndex(of: 1) ?? counts.firstIndex { $0 > 1 }
    }

    static func resolve(
        _ call: ReplayCall,
        session: SessionID,
        on connection: DaemonConnection
    ) async throws(ABError) -> Resolved {
        let encoded: JSONValue
        do {
            encoded = try JSONValue(encoding: call.params)
        } catch {
            throw ABError(.internalError, "cannot encode the params of \(call.method.rawValue)")
        }
        guard case .object(var members) = encoded else {
            return Resolved(params: encoded, needsSnapshot: false, replacedRefs: 0)
        }
        var resolved = Resolved(params: encoded, needsSnapshot: false, replacedRefs: 0)
        for slot in call.refSlots where members[slot.key] != nil {
            let probe = Probe(session: session, tab: call.tab, connection: connection)
            if let selector = await probe.firstMatch(of: slot.fallbacks) {
                members[slot.key] = .string(selector.description)
                resolved.replacedRefs += 1
            } else {
                resolved.needsSnapshot = true
            }
        }
        resolved.params = .object(members)
        return resolved
    }

    /// Counts the matches of selectors through `page.get count`, which changes nothing on the page.
    private struct Probe {
        var session: SessionID
        var tab: TabID?
        var connection: DaemonConnection

        func firstMatch(of selectors: [ActionTarget]) async -> ActionTarget? {
            guard !selectors.isEmpty else { return nil }
            let clock = ContinuousClock()
            let deadline = clock.now + ReplayResolver.settleWait
            while true {
                var counts: [Int] = []
                for selector in selectors {
                    counts.append(await count(selector))
                }
                if let index = ReplayResolver.choose(counts) {
                    return selectors[index]
                }
                guard clock.now < deadline else { return nil }
                try? await clock.sleep(for: ReplayResolver.pollInterval)
            }
        }

        /// A selector that cannot be counted, because the page or the selector is not usable, matches nothing.
        private func count(_ selector: ActionTarget) async -> Int {
            let params = PageGetParams(session: session, tab: tab, property: .count, target: selector)
            let result = try? await connection.call(.pageGet, params: params, as: PageGetResult.self)
            return result?.value.intValue ?? 0
        }
    }
}
