/// The descriptors of the network, console, route, emulation, and event commands, as a family of the ring in
/// `CommandCatalog+Descriptors`.
extension CommandCatalog {
    static func telemetryDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .networkList: networkListDescriptor
        case .networkClear: tabCommand(.networkClear, "Forget the recorded network requests of a tab.")
        case .consoleList: consoleListDescriptor
        case .consoleClear: tabCommand(.consoleClear, "Forget the recorded console messages of a tab.")
        case .consoleCapture: consoleCaptureDescriptor
        case .routeAdd: routeAddDescriptor
        case .routeList: tabCommand(.routeList, "List the request interception rules of a tab.", mutating: false)
        case .routeRemove: routeRemoveDescriptor
        case .routeClear: tabCommand(.routeClear, "Remove every request interception rule of a tab.")
        case .hello, .daemonStatus, .daemonStop, .sessionOpen, .sessionList, .sessionClose, .pageOpen, .pageSnapshot,
            .pageClick, .pageFill, .pageType, .pagePress, .pageWait, .pageEval, .pageScreenshot, .pageGet, .pageBack,
            .pageForward, .pageReload, .tabList, .tabNew, .tabSwitch, .tabClose, .dialogStatus, .dialogAccept,
            .dialogDismiss, .cookieList, .cookieSet, .cookieDelete, .cookieClear, .storageList, .storageGet,
            .storageSet, .storageDelete, .storageClear, .downloadList, .downloadWait, .pageUpload, .pagePDF,
            .emulateViewport, .emulateUserAgent, .emulateReset, .eventsList, .eventsSubscribe,
            .sessionResume, .sessionRelaunch, .sessionConnect,
            .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
            .controlHumanInput, .pageScreencast, .networkHar, .traceStart, .traceStop, .recordStart, .recordStop,
            .recordStatus, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            emulationAndEventsDescriptor(for: method)
        }
    }

    static func emulationAndEventsDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .emulateViewport: emulateViewportDescriptor
        case .emulateUserAgent: emulateUserAgentDescriptor
        case .emulateReset: tabCommand(.emulateReset, "Remove the viewport and user agent overrides of a tab.")
        case .eventsList: eventsListDescriptor
        case .eventsSubscribe: eventsSubscribeDescriptor
        case .hello, .daemonStatus, .daemonStop, .sessionOpen, .sessionList, .sessionClose, .pageOpen, .pageSnapshot,
            .pageClick, .pageFill, .pageType, .pagePress, .pageWait, .pageEval, .pageScreenshot, .pageGet, .pageBack,
            .pageForward, .pageReload, .tabList, .tabNew, .tabSwitch, .tabClose, .dialogStatus, .dialogAccept,
            .dialogDismiss, .cookieList, .cookieSet, .cookieDelete, .cookieClear, .storageList, .storageGet,
            .storageSet, .storageDelete, .storageClear, .downloadList, .downloadWait, .pageUpload, .pagePDF,
            .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture,
            .routeAdd, .routeList, .routeRemove, .routeClear,
            .sessionResume, .sessionRelaunch, .sessionConnect,
            .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
            .controlHumanInput, .pageScreencast, .networkHar, .traceStart, .traceStop, .recordStart, .recordStop,
            .recordStatus, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            phase4Descriptor(for: method)
        }
    }

    private static func tabCommand(_ method: RPCMethod, _ summary: String, mutating: Bool = true) -> CommandDescriptor {
        CommandDescriptor(
            method: method, summary: summary, isMutating: mutating, parameters: [sessionParameter, tabParameter])
    }

    private static let limitParameter = CommandParameter(
        "limit", .integer, isRequired: false, summary: "Keep only the newest entries, from 1 to 500.")

    private static let networkListDescriptor = CommandDescriptor(
        method: .networkList, summary: "List the network requests a tab made; credential headers stay redacted.",
        isMutating: false,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("status", .integer, isRequired: false, summary: "Keep only this HTTP status."),
            CommandParameter("url", .string, isRequired: false, summary: "Keep only URLs that contain this text."),
            limitParameter,
            CommandParameter(
                "showSensitive", .boolean, isRequired: false,
                summary: "Show Authorization, Cookie, Set-Cookie, and API key headers instead of [REDACTED].")
        ])
    private static let consoleCaptureDescriptor = CommandDescriptor(
        method: .consoleCapture,
        summary: "Turn page console and exception capture of a tab on or off. On enables the CDP Runtime domain, "
            + "which pages can detect; it is off by default.",
        isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("enabled", .boolean, summary: "True turns capture on, false turns it off.")
        ])
    private static let consoleListDescriptor = CommandDescriptor(
        method: .consoleList,
        summary: "List the console messages and uncaught exceptions of a tab. Page messages are recorded only "
            + "while `console.capture` is on; browser log entries always are.",
        isMutating: false,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter(
                "level", .string, isRequired: false,
                summary: "Keep only this level: debug, log, info, warning, or error."),
            limitParameter
        ])
    private static let routeAddDescriptor = CommandDescriptor(
        method: .routeAdd, summary: "Intercept the tab's requests whose URL matches a glob.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("pattern", .string, summary: "URL glob; * matches any text, the rest matches itself."),
            CommandParameter("action", .string, summary: "What to do: block, mock, or continue."),
            CommandParameter("status", .integer, isRequired: false, summary: "Mock response status (default 200)."),
            CommandParameter("body", .string, isRequired: false, summary: "Mock response body."),
            CommandParameter("contentType", .string, isRequired: false, summary: "Mock response content type."),
            CommandParameter("headers", .stringList, isRequired: false, summary: "Mock response headers as Name:Value.")
        ])
    private static let routeRemoveDescriptor = CommandDescriptor(
        method: .routeRemove, summary: "Remove one request interception rule.", isMutating: true,
        parameters: [sessionParameter, tabParameter, CommandParameter("id", .string, summary: "Rule id, such as r1.")])
    private static let emulateViewportDescriptor = CommandDescriptor(
        method: .emulateViewport, summary: "Override the viewport size of a tab.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("width", .integer, summary: "Width in CSS pixels."),
            CommandParameter("height", .integer, summary: "Height in CSS pixels."),
            CommandParameter("scale", .number, isRequired: false, summary: "Device scale factor (default 1)."),
            CommandParameter("mobile", .boolean, isRequired: false, summary: "Emulate a mobile device.")
        ])
    private static let emulateUserAgentDescriptor = CommandDescriptor(
        method: .emulateUserAgent, summary: "Override the user agent of a tab.", isMutating: true,
        parameters: [
            sessionParameter, tabParameter, CommandParameter("userAgent", .string, summary: "User agent string.")
        ])

    private static let sinceParameter = CommandParameter(
        "since", .integer, isRequired: false, summary: "Only events with a larger seq.")
    private static let kindsParameter = CommandParameter(
        "kinds", .stringList, isRequired: false, summary: "Event kinds to keep, such as navigated or consoleAdded.")

    private static let eventsListDescriptor = CommandDescriptor(
        method: .eventsList, summary: "List the recent events of a session.", isMutating: false,
        parameters: [
            sessionParameter,
            sinceParameter,
            CommandParameter("limit", .integer, isRequired: false, summary: "Return at most this many events."),
            kindsParameter
        ])
    private static let eventsSubscribeDescriptor = CommandDescriptor(
        method: .eventsSubscribe, summary: "Stream the events of a session as NDJSON on this connection.",
        isMutating: false,
        parameters: [
            sessionParameter,
            CommandParameter(
                "since", .integer, isRequired: false, summary: "Replay retained events with a larger seq first."),
            kindsParameter,
            CommandParameter("maxEvents", .integer, isRequired: false, summary: "End after this many events."),
            CommandParameter("timeoutMs", .integer, isRequired: false, summary: "End after this many milliseconds.")
        ])
}
