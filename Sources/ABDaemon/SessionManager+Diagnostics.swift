internal import ABChromium
internal import ABCore
internal import ABProtocol
internal import Foundation

/// Chromium tracing, action recording, and where their files go.
extension SessionManager {
    // MARK: - Output paths

    /// The validated output path: `requested` when given (absolute, no `..`), otherwise a new file named
    /// `<stem>-<milliseconds>.<ext>` in the session artifacts directory.
    func artifactPath(
        _ requested: String?,
        session id: SessionID,
        stem: String,
        extension fileExtension: String
    ) throws(ABError) -> String {
        if let requested {
            return try PathSandbox().validate(requested, purpose: "\(stem) output")
        }
        let directory = paths.sessionArtifactsDirectory(id)
        let stamp = Int64(Date().timeIntervalSince1970 * 1000)
        return try PathSandbox(root: directory).validate(
            directory + "/\(stem)-\(stamp).\(fileExtension)", purpose: "\(stem) output")
    }

    // MARK: - Tracing

    func startTrace(_ id: SessionID, categories: [String]) async throws(ABError) -> TraceStartResult {
        let coordinator = diagnostics
        let used = try await withPage(of: id, timeout: .seconds(10)) { browser, _ async throws(ABError) in
            guard await coordinator.beginTrace(id, browser: browser) else {
                throw ABError(
                    .invalidArguments, "a trace is already running in session \(id)",
                    hint: "run `froloth-browser trace stop` first", details: ["session": .string(id.rawValue)])
            }
            do throws(ABError) {
                return try await browser.startTracing(categories: categories)
            } catch {
                await coordinator.abandonTrace(id, browser: browser)
                throw error
            }
        }
        return TraceStartResult(session: id, categories: used)
    }

    func stopTrace(_ id: SessionID, path: String) async throws(ABError) -> TraceStopResult {
        let coordinator = diagnostics
        let summary = try await withPage(of: id, timeout: .seconds(60)) { browser, _ async throws(ABError) in
            guard await coordinator.endTrace(id, browser: browser) else {
                throw ABError(
                    .invalidArguments, "no trace is running in session \(id)",
                    hint: "run `froloth-browser trace start` first", details: ["session": .string(id.rawValue)])
            }
            return try await browser.stopTracing(writingTo: path, timeout: .seconds(55))
        }
        return TraceStopResult(session: id, path: summary.path, events: summary.events, bytes: summary.bytes)
    }

    // MARK: - Recording

    func startRecording(_ id: SessionID) async throws(ABError) -> RecordStartResult {
        try requireSession(id)
        return RecordStartResult(session: id, started: await diagnostics.startRecording(id))
    }

    func recordingStatus(_ id: SessionID) async -> RecordStatusResult {
        RecordStatusResult(
            session: id, recording: await diagnostics.isRecording(id), steps: await diagnostics.stepCount(id))
    }

    /// Ends the recording and writes it to `path` with mode 0600.
    func stopRecording(_ id: SessionID, path: String) async throws(ABError) -> RecordStopResult {
        guard let steps = await diagnostics.recordedSteps(id) else {
            throw ABError(
                .invalidArguments, "no recording is running in session \(id)",
                hint: "run `froloth-browser record start` first", details: ["session": .string(id.rawValue)])
        }
        let recording = ActionRecording(steps: steps)
        let bytes: [UInt8]
        do {
            bytes = try JSONCoding.encode(recording) + Array("\n".utf8)
        } catch {
            throw ABError(.internalError, "cannot encode the recording")
        }
        try ArtifactFile.writePrivate(bytes, to: path, what: "recording")
        // Stopped only once the file is safely written, so a failed write keeps the steps.
        _ = await diagnostics.stopRecording(id)
        return RecordStopResult(
            session: id, path: path, steps: steps.count, redactedSteps: steps.filter(\.isRedacted).count)
    }
}
