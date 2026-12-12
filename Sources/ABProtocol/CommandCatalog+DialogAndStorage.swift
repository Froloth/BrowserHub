/// The descriptors of the dialog, cookie, and Web Storage commands, as families of the ring in
/// `CommandCatalog+Descriptors`.
extension CommandCatalog {
    static func dialogDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .dialogStatus: dialogStatusDescriptor
        case .dialogAccept: dialogAcceptDescriptor
        case .dialogDismiss: dialogDismissDescriptor
        case .hello, .daemonStatus, .daemonStop, .sessionOpen, .sessionList, .sessionClose, .pageOpen, .pageSnapshot,
            .pageClick, .pageFill, .pageType, .pagePress, .pageWait, .pageEval, .pageScreenshot, .pageGet, .pageBack,
            .pageForward, .pageReload, .tabList, .tabNew, .tabSwitch, .tabClose, .cookieList, .cookieSet, .cookieDelete,
            .cookieClear, .storageList, .storageGet, .storageSet, .storageDelete, .storageClear, .downloadList,
            .downloadWait, .pageUpload, .pagePDF,
            .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture,
            .routeAdd, .routeList, .routeRemove, .routeClear,
            .emulateViewport, .emulateUserAgent, .emulateReset, .eventsList, .eventsSubscribe,
            .sessionResume, .sessionRelaunch, .sessionConnect,
            .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
            .controlHumanInput, .pageScreencast, .networkHar, .traceStart, .traceStop, .recordStart, .recordStop,
            .recordStatus, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            storageDescriptor(for: method)
        }
    }

    static func storageDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .cookieList: cookieListDescriptor
        case .cookieSet: cookieSetDescriptor
        case .cookieDelete: cookieDeleteDescriptor
        case .cookieClear: cookieClearDescriptor
        case .storageList: storageDescriptor(.storageList, "List the Web Storage entries of the tab's origin.")
        case .storageGet: storageDescriptor(.storageGet, "Read one Web Storage value.", key: true)
        case .storageSet: storageDescriptor(.storageSet, "Write one Web Storage value.", key: true, value: true)
        case .storageDelete: storageDescriptor(.storageDelete, "Remove one Web Storage key.", key: true)
        case .storageClear: storageDescriptor(.storageClear, "Remove every Web Storage entry of the tab's origin.")
        case .hello, .daemonStatus, .daemonStop, .sessionOpen, .sessionList, .sessionClose, .pageOpen, .pageSnapshot,
            .pageClick, .pageFill, .pageType, .pagePress, .pageWait, .pageEval, .pageScreenshot, .pageGet, .pageBack,
            .pageForward, .pageReload, .tabList, .tabNew, .tabSwitch, .tabClose, .dialogStatus, .dialogAccept,
            .dialogDismiss, .downloadList, .downloadWait, .pageUpload, .pagePDF,
            .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture,
            .routeAdd, .routeList, .routeRemove, .routeClear,
            .emulateViewport, .emulateUserAgent, .emulateReset, .eventsList, .eventsSubscribe,
            .sessionResume, .sessionRelaunch, .sessionConnect,
            .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
            .controlHumanInput, .pageScreencast, .networkHar, .traceStart, .traceStop, .recordStart, .recordStop,
            .recordStatus, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            transferDescriptor(for: method)
        }
    }

    // MARK: - Dialogs

    private static let dialogStatusDescriptor = CommandDescriptor(
        method: .dialogStatus, summary: "Show the JavaScript dialog that blocks a tab, if any.", isMutating: false,
        parameters: [sessionParameter, tabParameter])
    private static let dialogAcceptDescriptor = CommandDescriptor(
        method: .dialogAccept, summary: "Accept the open JavaScript dialog.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("text", .string, isRequired: false, summary: "Answer to a prompt() dialog."),
            timeoutParameter
        ])
    private static let dialogDismissDescriptor = CommandDescriptor(
        method: .dialogDismiss, summary: "Dismiss the open JavaScript dialog.", isMutating: true,
        parameters: [sessionParameter, tabParameter])

    // MARK: - Cookies

    private static let cookieListDescriptor = CommandDescriptor(
        method: .cookieList, summary: "List browser cookies; values stay redacted unless asked for.",
        isMutating: false,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter(
                "domain", .string, isRequired: false, summary: "Keep only cookies of this host and its subdomains."),
            CommandParameter(
                "showValues", .boolean, isRequired: false, summary: "Show cookie values instead of [REDACTED].")
        ])
    private static let cookieSetDescriptor = CommandDescriptor(
        method: .cookieSet, summary: "Set a cookie.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("name", .string, summary: "Cookie name."),
            CommandParameter("value", .string, summary: "Cookie value."),
            cookieURLParameter,
            cookieDomainParameter,
            cookiePathParameter,
            CommandParameter("secure", .boolean, isRequired: false, summary: "Send only over HTTPS."),
            CommandParameter("httpOnly", .boolean, isRequired: false, summary: "Hide the cookie from page scripts."),
            CommandParameter("sameSite", .string, isRequired: false, summary: "SameSite: Strict, Lax, or None.")
        ])
    private static let cookieDeleteDescriptor = CommandDescriptor(
        method: .cookieDelete, summary: "Delete cookies by name.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("name", .string, summary: "Cookie name."),
            cookieURLParameter,
            cookieDomainParameter,
            cookiePathParameter
        ])
    private static let cookieClearDescriptor = CommandDescriptor(
        method: .cookieClear, summary: "Delete every browser cookie of the session.", isMutating: true,
        parameters: [sessionParameter, tabParameter])

    private static let cookieURLParameter = CommandParameter(
        "url", .string, isRequired: false, summary: "URL the cookie belongs to. Defaults to the tab's URL.")
    private static let cookieDomainParameter = CommandParameter(
        "domain", .string, isRequired: false, summary: "Cookie domain, instead of a URL.")
    private static let cookiePathParameter = CommandParameter(
        "path", .string, isRequired: false, summary: "Cookie path.")

    // MARK: - Web Storage

    private static func storageDescriptor(
        _ method: RPCMethod,
        _ summary: String,
        key: Bool = false,
        value: Bool = false
    ) -> CommandDescriptor {
        var parameters = [
            sessionParameter,
            tabParameter,
            CommandParameter(
                "sessionStorage", .boolean, isRequired: false, summary: "Use sessionStorage instead of localStorage.")
        ]
        if key {
            parameters.append(CommandParameter("key", .string, summary: "Storage key."))
        }
        if value {
            parameters.append(CommandParameter("value", .string, summary: "Value to store."))
        }
        let isMutating = method != .storageList && method != .storageGet
        return CommandDescriptor(method: method, summary: summary, isMutating: isMutating, parameters: parameters)
    }
}
