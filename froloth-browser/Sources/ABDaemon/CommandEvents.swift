internal import ABCore
internal import ABProtocol

/// The session events a successful command causes, read from its result. Pure, so it is tested without a
/// browser. Console, network, and dialog events come from the tabs themselves (`PageSignal`).
enum CommandEvents {
    static func events(after method: RPCMethod, session: SessionID, result: JSONValue) -> [SessionEvent] {
        switch method {
        case .pageOpen, .pageBack, .pageForward, .pageReload:
            return navigation(session, result)
        case .pageClick, .pageFill, .pageType, .pagePress, .pageUpload, .pageHover, .pageSelect, .pageDrag,
            .pageScroll:
            return action(method, session, result)
        case .tabNew:
            return tab(.tabOpened, session, result["tab"])
        case .tabSwitch:
            return tab(.tabSwitched, session, result["tab"])
        case .tabClose:
            let closed = result["closedTab"]?.stringValue.flatMap { try? TabID(parsing: $0) }
            var event = SessionEvent(.tabClosed, session: session, tab: closed)
            event.text = result["activeTab"]?.stringValue.map { "active " + $0 }
            return [event]
        default:
            return []
        }
    }

    private static func navigation(_ session: SessionID, _ result: JSONValue) -> [SessionEvent] {
        guard result["navigated"]?.boolValue == true else { return [] }
        var event = SessionEvent(.navigated, session: session, tab: tabID(result["tab"]))
        event.url = result["url"]?.stringValue
        event.title = result["title"]?.stringValue
        return [event]
    }

    private static func action(_ method: RPCMethod, _ session: SessionID, _ result: JSONValue) -> [SessionEvent] {
        let tab = tabID(result["tab"])
        var completed = SessionEvent(.actionCompleted, session: session, tab: tab)
        completed.text = method.rawValue
        completed.url = result["url"]?.stringValue
        var events = [completed]
        if result["navigated"]?.boolValue == true {
            var navigated = SessionEvent(.navigated, session: session, tab: tab)
            navigated.url = completed.url
            events.append(navigated)
        }
        if let opened = tabID(result["openedTab"]) {
            events.append(SessionEvent(.tabOpened, session: session, tab: opened))
        }
        return events
    }

    private static func tab(_ kind: SessionEventKind, _ session: SessionID, _ info: JSONValue?) -> [SessionEvent] {
        guard let info else { return [] }
        var event = SessionEvent(kind, session: session, tab: tabID(info["id"]))
        event.url = info["url"]?.stringValue
        event.title = info["title"]?.stringValue
        return [event]
    }

    // MARK: - Control lease

    /// `control.requested`: the reason by name, the agent's own words when it gave any, and the gate.
    static func controlRequested(_ reason: ControlReason, session: SessionID) -> SessionEvent {
        var event = SessionEvent(.controlRequested, session: session)
        switch reason {
        case .agentRequested(let text):
            event.text = text.map { "\(reason.name): \($0)" } ?? reason.name
        case .gateDetected(let gate):
            event.text = "\(reason.name): \(gate.kind.rawValue)"
            event.gate = gate
            event.tab = gate.tab
        case .humanRequested:
            event.text = reason.name
        }
        return event
    }

    /// `control.released`: whether the active tab moved, and nothing else about the page.
    static func controlReleased(urlChanged: Bool, session: SessionID) -> SessionEvent {
        var event = SessionEvent(.controlReleased, session: session)
        event.urlChanged = urlChanged
        return event
    }

    /// `control.humanInput`: the redacted summary of what a person did.
    static func humanInput(_ params: HumanInputParams) -> SessionEvent {
        // A tab that was switched to or closed is what the action names, not the tab it ran in.
        let tab = [.tabSwitch, .tabNew, .tabClose].contains(params.action) ? nil : params.tab
        var event = SessionEvent(.humanInput, session: params.session, tab: tab)
        event.text = params.redactedSummary
        return event
    }

    private static func tabID(_ value: JSONValue?) -> TabID? {
        value?.stringValue.flatMap { try? TabID(parsing: $0) }
    }
}
