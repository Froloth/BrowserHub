internal import ABChromium
internal import ABCore
internal import ABProtocol

/// Tracks the action recording and the Chromium trace of every session.
///
/// A trace belongs to one browser, held weakly: a session whose browser was relaunched, crashed, or
/// closed does not report a trace that no longer exists, even if a new browser reuses the old address.
actor SessionDiagnosticsCoordinator {
    private struct Recording {
        var steps: [RecordedStep] = []
    }

    private var recordings: [SessionID: Recording] = [:]
    private struct TraceOwner {
        weak var browser: ChromiumBrowser?
    }

    private var traces: [SessionID: TraceOwner] = [:]

    init() {}

    // MARK: - Recording

    /// Starts a recording. Returns false when one is already running; it keeps its steps.
    func startRecording(_ session: SessionID) -> Bool {
        guard recordings[session] == nil else { return false }
        recordings[session] = Recording()
        return true
    }

    func isRecording(_ session: SessionID) -> Bool {
        recordings[session] != nil
    }

    func stepCount(_ session: SessionID) -> Int {
        recordings[session]?.steps.count ?? 0
    }

    /// Appends a step to a running recording. Consecutive human-input markers collapse into one.
    func append(_ step: RecordedStep, to session: SessionID) {
        guard var recording = recordings[session] else { return }
        if step.method == RPCMethod.controlHumanInput.rawValue,
            recording.steps.last?.method == RPCMethod.controlHumanInput.rawValue {
            return
        }
        recording.steps.append(step)
        recordings[session] = recording
    }

    /// The steps of a running recording, or nil when none is running.
    func recordedSteps(_ session: SessionID) -> [RecordedStep]? {
        recordings[session]?.steps
    }

    /// Ends the recording and returns its steps, or nil when none was running.
    func stopRecording(_ session: SessionID) -> [RecordedStep]? {
        recordings.removeValue(forKey: session)?.steps
    }

    // MARK: - Tracing

    /// Marks a trace of `browser` as running. Returns false when one already runs in that browser.
    func beginTrace(_ session: SessionID, browser: ChromiumBrowser) -> Bool {
        guard traces[session]?.browser !== browser else { return false }
        traces[session] = TraceOwner(browser: browser)
        return true
    }

    /// Forgets a trace start that the browser refused.
    func abandonTrace(_ session: SessionID, browser: ChromiumBrowser) {
        if traces[session]?.browser === browser {
            traces[session] = nil
        }
    }

    /// Ends the trace bookkeeping. Returns false when no trace runs in `browser`.
    func endTrace(_ session: SessionID, browser: ChromiumBrowser) -> Bool {
        let running = traces[session]?.browser === browser
        traces[session] = nil
        return running
    }
}
