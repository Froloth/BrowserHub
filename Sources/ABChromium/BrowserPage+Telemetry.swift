internal import ABCDP
public import ABCore
internal import Foundation

/// Network and console capture: `Network.*`, `Runtime.consoleAPICalled`, `Runtime.exceptionThrown`, and
/// `Log.entryAdded` events of the tab's session land in bounded buffers of 500 entries each. The `Runtime`
/// events arrive only while console capture is on, because `Runtime.enable` is detectable by the page.
extension BrowserPage {
    // MARK: - Public queries

    /// The recorded requests that pass `filter`, oldest first, and how many the full buffer dropped.
    /// Credential headers are redacted unless `showSensitive` is true.
    public func networkRecords(
        _ filter: NetworkFilter,
        showSensitive: Bool = false
    ) async throws(ABError) -> (records: [NetworkRecord], dropped: Int) {
        try await ensureAttached()
        let kept = filter.apply(telemetry.network.elements)
        return (showSensitive ? kept : kept.map { $0.masked() }, telemetry.network.droppedCount)
    }

    /// Forgets the recorded requests. Returns how many there were.
    public func clearNetworkRecords() async throws(ABError) -> Int {
        try await ensureAttached()
        telemetry.earlyRequestHeaders.removeAll()
        return telemetry.network.removeAll()
    }

    /// The console entries of `level` (every level when nil), oldest first, at most the newest `limit`.
    public func consoleEntries(
        level: ConsoleLevel?,
        limit: Int?
    ) async throws(ABError) -> (entries: [ConsoleEntry], dropped: Int) {
        try await ensureAttached()
        let kept = telemetry.console.elements.filter { entry in level.map { entry.level == $0 } ?? true }
        return (limit.map { Array(kept.suffix(max(0, $0))) } ?? kept, telemetry.console.droppedCount)
    }

    /// Whether page console messages and exceptions are recorded (`setConsoleCapture`).
    public var isCapturingConsole: Bool {
        captureConsole
    }

    /// Turns page console and exception capture on or off for this tab and its out-of-process frames. On sends
    /// `Runtime.enable`, which the page can detect. Returns whether the state changed.
    @discardableResult
    public func setConsoleCapture(_ enabled: Bool) async throws(ABError) -> Bool {
        guard enabled != captureConsole else { return false }
        captureConsole = enabled
        guard attached else { return true }
        let method = enabled ? "Runtime.enable" : "Runtime.disable"
        do throws(ABError) {
            _ = try await send(method, sessionID: mainSessionID)
        } catch {
            captureConsole = !enabled
            throw error
        }
        for sessionID in oopifTargets.keys {
            _ = try? await sendAllowingRemoteFailure(method, sessionID: sessionID)
        }
        return true
    }

    public func clearConsoleEntries() async throws(ABError) -> Int {
        try await ensureAttached()
        return telemetry.console.removeAll()
    }

    // MARK: - Attachment

    /// Turns on the CDP domains that report requests and browser log entries. `Runtime` stays off unless
    /// console capture is on.
    func enableTelemetryDomains() async throws(ABError) {
        _ = try await send("Network.enable", sessionID: mainSessionID)
        _ = try await send("Log.enable", sessionID: mainSessionID)
    }

    // MARK: - Event handling

    /// Handles the CDP events that `handleEvent` does not.
    func handleTelemetryEvent(_ event: CDPEvent) {
        switch event.method {
        case "Network.requestWillBeSent":
            recordRequest(event.params)
        case "Network.requestWillBeSentExtraInfo":
            recordExtraRequestHeaders(event.params)
        case "Network.responseReceived", "Network.responseReceivedExtraInfo":
            recordResponse(event.params, extraInfo: event.method.hasSuffix("ExtraInfo"))
        case "Network.loadingFinished", "Network.loadingFailed":
            recordCompletion(event.params)
        case "Runtime.consoleAPICalled", "Runtime.exceptionThrown", "Log.entryAdded":
            if let entry = Self.consoleEntry(from: event, tab: tabID, now: Self.nowMs()) {
                telemetry.console.append(entry)
                signals.emit(.console(entry), from: tabID)
            }
        case "Fetch.requestPaused":
            handlePausedRequest(event)
        default:
            break
        }
    }

    /// Reports a dialog that opened or closed; `handleDialogEvent` has already updated `openDialog`.
    func emitDialogSignal(_ event: CDPEvent) {
        if event.method == "Page.javascriptDialogOpening", let dialog = openDialog?.dialog {
            signals.emit(.dialogOpened(dialog), from: tabID)
        } else if event.method == "Page.javascriptDialogClosed" {
            signals.emit(.dialogClosed, from: tabID)
        }
    }

    private func recordRequest(_ params: JSONValue) {
        guard let requestID = params["requestId"]?.stringValue, let request = params["request"] else { return }
        if let redirect = params["redirectResponse"] {
            // The earlier hop of a redirect chain ends here; the new hop keeps the same request id.
            complete(requestID) { record in
                record.status = redirect["status"]?.intValue
                record.mimeType = redirect["mimeType"]?.stringValue
                record.responseHeaders = Self.headers(redirect["headers"])
            }
        }
        var record = NetworkRecord(
            requestId: requestID, url: request["url"]?.stringValue ?? "",
            method: request["method"]?.stringValue ?? "GET", timestampMs: Self.nowMs(), tab: tabID)
        record.resourceType = params["type"]?.stringValue
        record.requestHeaders = Self.merge(
            Self.headers(request["headers"]), telemetry.earlyRequestHeaders.removeValue(forKey: requestID) ?? [])
        telemetry.network.append(record)
    }

    private func recordExtraRequestHeaders(_ params: JSONValue) {
        guard let requestID = params["requestId"]?.stringValue else { return }
        let extra = Self.headers(params["headers"])
        let isOpen: (NetworkRecord) -> Bool = { $0.requestId == requestID && !$0.finished }
        let updated = telemetry.network.updateLast(where: isOpen) { record in
            record.requestHeaders = Self.merge(record.requestHeaders, extra)
        }
        if updated == nil {
            if telemetry.earlyRequestHeaders.count >= TelemetryLimits.networkRecords {
                telemetry.earlyRequestHeaders.removeAll()
            }
            telemetry.earlyRequestHeaders[requestID] = extra
        }
    }

    private func recordResponse(_ params: JSONValue, extraInfo: Bool) {
        guard let requestID = params["requestId"]?.stringValue else { return }
        let response = extraInfo ? params : (params["response"] ?? .null)
        let matches: (NetworkRecord) -> Bool = { $0.requestId == requestID }
        telemetry.network.updateLast(where: matches) { record in
            record.status = (extraInfo ? response["statusCode"] : response["status"])?.intValue ?? record.status
            if !extraInfo {
                record.mimeType = response["mimeType"]?.stringValue
                record.resourceType = params["type"]?.stringValue ?? record.resourceType
            }
            record.responseHeaders = Self.merge(record.responseHeaders, Self.headers(response["headers"]))
        }
    }

    private func recordCompletion(_ params: JSONValue) {
        guard let requestID = params["requestId"]?.stringValue else { return }
        complete(requestID) { record in
            if let length = params["encodedDataLength"]?.intValue {
                record.encodedDataLength = length
            }
            record.errorText = params["errorText"]?.stringValue ?? record.errorText
        }
    }

    /// Marks the newest open record of `requestID` finished and reports it.
    private func complete(_ requestID: String, _ change: (inout NetworkRecord) -> Void) {
        let isOpen: (NetworkRecord) -> Bool = { $0.requestId == requestID && !$0.finished }
        let finished = telemetry.network.updateLast(where: isOpen) { record in
            change(&record)
            record.finished = true
        }
        if let finished {
            signals.emit(.network(finished.masked()), from: tabID)
        }
    }

    // MARK: - Parsing

    static func nowMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    private static func headers(_ value: JSONValue?) -> [HTTPHeader] {
        guard case .object(let object)? = value else { return [] }
        var flat: [String: String] = [:]
        for (name, raw) in object {
            flat[name] = raw.stringValue ?? ""
        }
        return HTTPHeader.sortedByName(flat)
    }

    /// `base` with the headers of `extra` added; a header in both takes the value from `extra`.
    private static func merge(_ base: [HTTPHeader], _ extra: [HTTPHeader]) -> [HTTPHeader] {
        guard !extra.isEmpty else { return base }
        var byName: [String: HTTPHeader] = [:]
        for header in base + extra {
            byName[header.name.lowercased()] = header
        }
        return byName.values.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    static func consoleEntry(from event: CDPEvent, tab: TabID, now: Int64) -> ConsoleEntry? {
        let params = event.params
        switch event.method {
        case "Runtime.consoleAPICalled":
            let text = (params["args"]?.arrayValue ?? []).map(remoteObjectText).joined(separator: " ")
            var entry = ConsoleEntry(
                level: ConsoleLevel(cdpName: params["type"]?.stringValue ?? "log"), source: .console, text: text,
                timestampMs: now, tab: tab)
            let frame = params["stackTrace"]?["callFrames"]?.arrayValue?.first
            entry.url = frame?["url"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            entry.lineNumber = frame?["lineNumber"]?.intValue
            return entry
        case "Runtime.exceptionThrown":
            guard let details = params["exceptionDetails"] else { return nil }
            let text = details["exception"]?["description"]?.stringValue ?? details["text"]?.stringValue ?? "exception"
            var entry = ConsoleEntry(level: .error, source: .exception, text: text, timestampMs: now, tab: tab)
            entry.url = details["url"]?.stringValue
            entry.lineNumber = details["lineNumber"]?.intValue
            return entry
        default:
            guard let logEntry = params["entry"] else { return nil }
            var entry = ConsoleEntry(
                level: ConsoleLevel(cdpName: logEntry["level"]?.stringValue ?? "info"), source: .browser,
                text: logEntry["text"]?.stringValue ?? "", timestampMs: now, tab: tab)
            entry.url = logEntry["url"]?.stringValue
            entry.lineNumber = logEntry["lineNumber"]?.intValue
            return entry
        }
    }

    /// How `console.log` would print one argument: strings as they are, other values by their description.
    private static func remoteObjectText(_ object: JSONValue) -> String {
        if let text = object["value"]?.stringValue {
            return text
        }
        if let unserializable = object["unserializableValue"]?.stringValue {
            return unserializable
        }
        if let description = object["description"]?.stringValue {
            return description
        }
        switch object["value"] {
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let number):
            return number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
        case .null: return "null"
        default: return object["type"]?.stringValue ?? ""
        }
    }
}
