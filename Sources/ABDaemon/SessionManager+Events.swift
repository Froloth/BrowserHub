internal import ABChromium
internal import ABCore

/// The event logs of the sessions. A log is created when its session first opens and lives as long as the
/// daemon, so `seq` keeps growing across a close and a later open of the same session.
extension SessionManager {
    func existingEventHub(for id: SessionID) -> SessionEventHub? {
        eventHubs[id]
    }

    func eventHub(for id: SessionID) -> SessionEventHub {
        if let hub = eventHubs[id] {
            return hub
        }
        let hub = SessionEventHub(session: id)
        eventHubs[id] = hub
        return hub
    }

    /// Routes the tab signals of a new browser into the session's log and posts `kind`.
    func announce(_ kind: SessionEventKind, session id: SessionID, browser: ChromiumBrowser) {
        let hub = eventHub(for: id)
        browser.tabs.signals.connect { tab, signal in
            hub.post(signal, from: tab)
        }
        var event = SessionEvent(kind, session: id)
        event.headless = browser.headless
        hub.post(event)
    }

    /// Ends every watcher. Called once every session is closed, when the daemon stops.
    func closeEventHubs() async {
        for hub in eventHubs.values {
            await hub.settle()
            await hub.close()
        }
    }
}
