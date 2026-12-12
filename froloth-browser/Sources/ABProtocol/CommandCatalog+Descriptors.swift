/// The descriptors, grouped by command family.
///
/// Each family's switch names every `RPCMethod`: its own methods map to descriptors and the methods of the
/// other families go on to the next family. The families form a ring, so every method reaches its own
/// family within one round, and a new method must be placed in every switch before the package compiles.
extension CommandCatalog {
    static func daemonDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .hello: helloDescriptor
        case .daemonStatus: daemonStatusDescriptor
        case .daemonStop: daemonStopDescriptor
        case .sessionOpen, .sessionList, .sessionClose, .pageOpen, .pageSnapshot, .pageClick, .pageFill, .pageType,
            .pagePress, .pageWait, .pageEval, .pageScreenshot, .pageGet, .pageBack, .pageForward, .pageReload, .tabList,
            .tabNew, .tabSwitch, .tabClose, .dialogStatus, .dialogAccept, .dialogDismiss, .cookieList, .cookieSet,
            .cookieDelete, .cookieClear, .storageList, .storageGet, .storageSet, .storageDelete, .storageClear,
            .downloadList, .downloadWait, .pageUpload, .pagePDF,
            .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture,
            .routeAdd, .routeList, .routeRemove, .routeClear,
            .emulateViewport, .emulateUserAgent, .emulateReset, .eventsList, .eventsSubscribe,
            .sessionResume, .sessionRelaunch, .sessionConnect,
            .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
            .controlHumanInput, .pageScreencast, .networkHar, .traceStart, .traceStop, .recordStart, .recordStop,
            .recordStatus, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            sessionDescriptor(for: method)
        }
    }

    private static func sessionDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .sessionOpen: sessionOpenDescriptor
        case .sessionList: sessionListDescriptor
        case .sessionClose: sessionCloseDescriptor
        case .sessionResume: sessionResumeDescriptor
        case .sessionRelaunch: sessionRelaunchDescriptor
        case .sessionConnect: connectDescriptor(method: .sessionConnect)
        case .hello, .daemonStatus, .daemonStop, .pageOpen, .pageSnapshot, .pageClick, .pageFill, .pageType, .pagePress,
            .pageWait, .pageEval, .pageScreenshot, .pageGet, .pageBack, .pageForward, .pageReload, .tabList, .tabNew,
            .tabSwitch, .tabClose, .dialogStatus, .dialogAccept, .dialogDismiss, .cookieList, .cookieSet, .cookieDelete,
            .cookieClear, .storageList, .storageGet, .storageSet, .storageDelete, .storageClear, .downloadList,
            .downloadWait, .pageUpload, .pagePDF,
            .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture,
            .routeAdd, .routeList, .routeRemove, .routeClear,
            .emulateViewport, .emulateUserAgent, .emulateReset, .eventsList, .eventsSubscribe,
            .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
            .controlHumanInput, .pageScreencast, .networkHar, .traceStart, .traceStop, .recordStart, .recordStop,
            .recordStatus, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            pageNavigationDescriptor(for: method)
        }
    }

    private static func pageNavigationDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .pageOpen: pageOpenDescriptor
        case .pageBack: historyDescriptor(.pageBack, "Navigate back in session history.")
        case .pageForward: historyDescriptor(.pageForward, "Navigate forward in session history.")
        case .pageReload: historyDescriptor(.pageReload, "Reload the current page.")
        case .hello, .daemonStatus, .daemonStop, .sessionOpen, .sessionList, .sessionClose, .pageSnapshot, .pageClick,
            .pageFill, .pageType, .pagePress, .pageWait, .pageEval, .pageScreenshot, .pageGet, .tabList, .tabNew,
            .tabSwitch, .tabClose, .dialogStatus, .dialogAccept, .dialogDismiss, .cookieList, .cookieSet, .cookieDelete,
            .cookieClear, .storageList, .storageGet, .storageSet, .storageDelete, .storageClear, .downloadList,
            .downloadWait, .pageUpload, .pagePDF,
            .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture,
            .routeAdd, .routeList, .routeRemove, .routeClear,
            .emulateViewport, .emulateUserAgent, .emulateReset, .eventsList, .eventsSubscribe,
            .sessionResume, .sessionRelaunch, .sessionConnect,
            .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
            .controlHumanInput, .pageScreencast, .networkHar, .traceStart, .traceStop, .recordStart, .recordStop,
            .recordStatus, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            pageActionDescriptor(for: method)
        }
    }

    private static func pageActionDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .pageClick: pageClickDescriptor
        case .pageFill: pageFillDescriptor
        case .pageType: pageTypeDescriptor
        case .pagePress: pagePressDescriptor
        case .pageEval: pageEvalDescriptor
        case .hello, .daemonStatus, .daemonStop, .sessionOpen, .sessionList, .sessionClose, .pageOpen, .pageSnapshot,
            .pageWait, .pageScreenshot, .pageGet, .pageBack, .pageForward, .pageReload, .tabList, .tabNew, .tabSwitch,
            .tabClose, .dialogStatus, .dialogAccept, .dialogDismiss, .cookieList, .cookieSet, .cookieDelete,
            .cookieClear, .storageList, .storageGet, .storageSet, .storageDelete, .storageClear, .downloadList,
            .downloadWait, .pageUpload, .pagePDF,
            .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture,
            .routeAdd, .routeList, .routeRemove, .routeClear,
            .emulateViewport, .emulateUserAgent, .emulateReset, .eventsList, .eventsSubscribe,
            .sessionResume, .sessionRelaunch, .sessionConnect,
            .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
            .controlHumanInput, .pageScreencast, .networkHar, .traceStart, .traceStop, .recordStart, .recordStop,
            .recordStatus, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            pageQueryDescriptor(for: method)
        }
    }

    private static func pageQueryDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .pageSnapshot: pageSnapshotDescriptor
        case .pageWait: pageWaitDescriptor
        case .pageScreenshot: pageScreenshotDescriptor
        case .pageGet: pageGetDescriptor
        case .hello, .daemonStatus, .daemonStop, .sessionOpen, .sessionList, .sessionClose, .pageOpen, .pageClick,
            .pageFill, .pageType, .pagePress, .pageEval, .pageBack, .pageForward, .pageReload, .tabList, .tabNew,
            .tabSwitch, .tabClose, .dialogStatus, .dialogAccept, .dialogDismiss, .cookieList, .cookieSet, .cookieDelete,
            .cookieClear, .storageList, .storageGet, .storageSet, .storageDelete, .storageClear, .downloadList,
            .downloadWait, .pageUpload, .pagePDF,
            .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture,
            .routeAdd, .routeList, .routeRemove, .routeClear,
            .emulateViewport, .emulateUserAgent, .emulateReset, .eventsList, .eventsSubscribe,
            .sessionResume, .sessionRelaunch, .sessionConnect,
            .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
            .controlHumanInput, .pageScreencast, .networkHar, .traceStart, .traceStop, .recordStart, .recordStop,
            .recordStatus, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            tabDescriptor(for: method)
        }
    }

    private static func tabDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .tabList: tabListDescriptor
        case .tabNew: tabNewDescriptor
        case .tabSwitch: tabSwitchDescriptor
        case .tabClose: tabCloseDescriptor
        case .hello, .daemonStatus, .daemonStop, .sessionOpen, .sessionList, .sessionClose, .pageOpen, .pageSnapshot,
            .pageClick, .pageFill, .pageType, .pagePress, .pageWait, .pageEval, .pageScreenshot, .pageGet, .pageBack,
            .pageForward, .pageReload, .dialogStatus, .dialogAccept, .dialogDismiss, .cookieList, .cookieSet,
            .cookieDelete, .cookieClear, .storageList, .storageGet, .storageSet, .storageDelete, .storageClear,
            .downloadList, .downloadWait, .pageUpload, .pagePDF,
            .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture,
            .routeAdd, .routeList, .routeRemove, .routeClear,
            .emulateViewport, .emulateUserAgent, .emulateReset, .eventsList, .eventsSubscribe,
            .sessionResume, .sessionRelaunch, .sessionConnect,
            .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
            .controlHumanInput, .pageScreencast, .networkHar, .traceStart, .traceStop, .recordStart, .recordStop,
            .recordStatus, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            controlDescriptor(for: method)
        }
    }

}

/// The descriptors of each command.
extension CommandCatalog {
    // MARK: - Daemon and session

    private static let helloDescriptor = CommandDescriptor(
        method: .hello, summary: "Start a connection and compare versions.", isMutating: false,
        parameters: [
            CommandParameter("protocolVersion", .integer, summary: "Protocol version the client speaks."),
            CommandParameter("clientBuild", .string, summary: "Build identity of the client."),
            CommandParameter(
                "agent", .string, isRequired: false,
                summary: "Agent behind the client, such as Claude Code or Codex. Names it in the write queue."),
            CommandParameter(
                "agentSession", .string, isRequired: false, summary: "That agent's session ID."),
            CommandParameter(
                "project", .string, isRequired: false, summary: "Project folder name of the agent session.")
        ])
    private static let daemonStatusDescriptor = CommandDescriptor(
        method: .daemonStatus, summary: "Show whether the daemon is running.", isMutating: false, parameters: [])
    private static let daemonStopDescriptor = CommandDescriptor(
        method: .daemonStop, summary: "Close every session and stop the daemon.", isMutating: true, parameters: [])
    private static let sessionOpenDescriptor = CommandDescriptor(
        method: .sessionOpen,
        summary: "Start the session's browser, or reuse it. It is a dedicated Chrome that sites can recognize as "
            + "automated (navigator.webdriver is true; headless reports HeadlessChrome in its user agent).",
        isMutating: true,
        parameters: [
            sessionParameter,
            CommandParameter(
                "profile", .string, isRequired: false,
                summary: "Named profile that outlives the session. Without it the profile is deleted on close."),
            CommandParameter(
                "allowDomains", .stringList, isRequired: false,
                summary: "Hosts the session may open (example.com or *.example.com); others are blocked."),
            CommandParameter(
                "denyDomains", .stringList, isRequired: false,
                summary: "Hosts the session may never open; deny rules win over allow rules."),
            CommandParameter(
                "allowEval", .boolean, isRequired: false, summary: "False blocks eval and wait --fn page scripts."),
            headlessParameter
        ])
    private static let sessionListDescriptor = CommandDescriptor(
        method: .sessionList, summary: "List live sessions.", isMutating: false, parameters: [])
    private static let sessionCloseDescriptor = CommandDescriptor(
        method: .sessionClose, summary: "Close the session and its browser.", isMutating: true,
        parameters: [sessionParameter])

    // MARK: - Tabs

    private static let tabListDescriptor = CommandDescriptor(
        method: .tabList, summary: "List open tabs in the session.", isMutating: false,
        parameters: [sessionParameter])
    private static let tabNewDescriptor = CommandDescriptor(
        method: .tabNew, summary: "Open a new tab and make it active.", isMutating: true,
        parameters: [
            sessionParameter,
            CommandParameter(
                "url", .string, isRequired: false, summary: "Optional URL to open (http, https, or about:blank)."),
            timeoutParameter
        ])
    private static let tabSwitchDescriptor = CommandDescriptor(
        method: .tabSwitch, summary: "Switch the active tab in the session.", isMutating: true,
        parameters: [
            sessionParameter,
            CommandParameter("tab", .string, isRequired: true, summary: "Tab identifier to make active, such as t2.")
        ])
    private static let tabCloseDescriptor = CommandDescriptor(
        method: .tabClose, summary: "Close a tab in the session.", isMutating: true,
        parameters: [sessionParameter, tabParameter])

    // MARK: - Page navigation

    private static let pageOpenDescriptor = CommandDescriptor(
        method: .pageOpen, summary: "Navigate a tab to a URL.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("url", .string, summary: "URL to open (http, https, or about:blank)."),
            timeoutParameter
        ])

    private static func historyDescriptor(_ method: RPCMethod, _ summary: String) -> CommandDescriptor {
        CommandDescriptor(
            method: method, summary: summary, isMutating: true,
            parameters: [sessionParameter, tabParameter, timeoutParameter])
    }

    // MARK: - Page actions

    private static let pageClickDescriptor = CommandDescriptor(
        method: .pageClick, summary: "Click an element.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            targetParameter,
            CommandParameter("button", .string, isRequired: false, summary: "Mouse button: left, middle, or right."),
            CommandParameter("doubleClick", .boolean, isRequired: false, summary: "Perform a double click."),
            expectedGenerationParameter,
            includeSnapshotParameter,
            timeoutParameter
        ])
    private static let pageFillDescriptor = CommandDescriptor(
        method: .pageFill, summary: "Clear and fill an editable element or select option.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            targetParameter,
            CommandParameter("value", .string, summary: "Text value or option to fill."),
            CommandParameter(
                "secretEnv", .string, isRequired: false,
                summary: "Environment variable name the secret came from, kept as a placeholder in recordings."),
            CommandParameter(
                "secret", .boolean, isRequired: false,
                summary: "True when the value is secret and must stay redacted in recordings."),
            expectedGenerationParameter,
            includeSnapshotParameter,
            timeoutParameter
        ])
    private static let pageTypeDescriptor = CommandDescriptor(
        method: .pageType, summary: "Type text into an element one character at a time.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            targetParameter,
            CommandParameter("text", .string, summary: "Text to type."),
            CommandParameter(
                "secret", .boolean, isRequired: false,
                summary: "True when the typed text is secret and must stay redacted in recordings."),
            expectedGenerationParameter,
            includeSnapshotParameter,
            timeoutParameter
        ])
    private static let pagePressDescriptor = CommandDescriptor(
        method: .pagePress, summary: "Press a key or key combination.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("key", .string, summary: "Key name or combination, such as Enter or Shift+Tab."),
            CommandParameter(
                "target", .string, isRequired: false, summary: "Optional \(targetForms) to focus first."),
            expectedGenerationParameter,
            includeSnapshotParameter,
            timeoutParameter
        ])
    private static let worldParameter = CommandParameter(
        "world", .string, isRequired: false,
        summary: "Where the script runs: isolated (default, invisible to the page) or main (shares the page's "
            + "globals; pages can detect it).")
    private static let pageEvalDescriptor = CommandDescriptor(
        method: .pageEval,
        summary: "Evaluate a JavaScript expression in the page's isolated world: it sees the DOM, not page variables.",
        isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("expression", .string, summary: "JavaScript expression to evaluate."),
            worldParameter,
            timeoutParameter
        ])

    // MARK: - Page queries

    private static let pageSnapshotDescriptor = CommandDescriptor(
        method: .pageSnapshot, summary: "Capture the semantic accessibility tree with element refs.",
        isMutating: false,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter(
                "mode", .string, isRequired: false, summary: "Snapshot mode: interactive, full, or text."),
            CommandParameter(
                "scope", .string, isRequired: false,
                summary: "Element or frame ref (@eN or @fN) whose subtree is the whole snapshot."),
            CommandParameter(
                "depth", .integer, isRequired: false,
                summary: "Levels of the tree to keep, from 1; deeper nodes are counted, not shown."),
            CommandParameter(
                "viewport", .boolean, isRequired: false, summary: "Keep only content inside the viewport."),
            CommandParameter(
                "diff", .boolean, isRequired: false,
                summary: "Show only what changed since the previous snapshot of the same mode."),
            CommandParameter(
                "maxTokens", .integer, isRequired: false,
                summary: "Size budget for the text form, at 4 bytes per token; the rest is counted, not shown.")
        ])
    private static let pageWaitDescriptor = CommandDescriptor(
        method: .pageWait, summary: "Wait for an element state, text, URL, load, or predicate.", isMutating: false,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("target", .string, isRequired: false, summary: "Optional \(targetForms)."),
            CommandParameter(
                "state", .string, isRequired: false,
                summary: "Expected target state: visible, attached, hidden, or detached."),
            CommandParameter("text", .string, isRequired: false, summary: "Text substring to wait for in the page."),
            CommandParameter("url", .string, isRequired: false, summary: "URL substring to wait for."),
            CommandParameter("load", .boolean, isRequired: false, summary: "Wait for document load completion."),
            CommandParameter(
                "fn", .string, isRequired: false,
                summary: "JavaScript predicate expression returning truthy when done; runs in the isolated world."),
            worldParameter,
            timeoutParameter
        ])
    private static let pageScreenshotDescriptor = CommandDescriptor(
        method: .pageScreenshot, summary: "Capture a PNG screenshot of the page.", isMutating: false,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("outputPath", .string, isRequired: false, summary: "Destination PNG file path."),
            CommandParameter("fullPage", .boolean, isRequired: false, summary: "Capture beyond the viewport."),
            CommandParameter(
                "inline", .boolean, isRequired: false,
                summary: "Return base64 image data inline instead of a file path.")
        ])
    private static let pageGetDescriptor = CommandDescriptor(
        method: .pageGet, summary: "Read a property of the page or an element.", isMutating: false,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter(
                "property", .string, summary: "Property name: url, title, text, value, html, attr, or count."),
            CommandParameter("target", .string, isRequired: false, summary: "Target \(targetForms)."),
            CommandParameter(
                "attribute", .string, isRequired: false, summary: "Attribute name when property is attr."),
            expectedGenerationParameter
        ])

    // MARK: - Shared parameters

    /// The accepted target forms, for help text.
    static let targetForms = "@eN ref, css=<selector>, text=<text>, or role=<role>[name=\"…\"]"

    static let sessionParameter = CommandParameter("session", .string, summary: "Session name.")
    static let tabParameter = CommandParameter(
        "tab", .string, isRequired: false, summary: "Target tab identifier, such as t1. Defaults to the active tab.")
    static let targetParameter = CommandParameter("target", .string, summary: "Target \(targetForms).")
    static let timeoutParameter = CommandParameter(
        "timeoutMs", .integer, isRequired: false, summary: "Timeout in milliseconds.")
    static let expectedGenerationParameter = CommandParameter(
        "expectedGeneration", .integer, isRequired: false, summary: "Expected snapshot generation.")
    static let includeSnapshotParameter = CommandParameter(
        "includeSnapshot", .boolean, isRequired: false, summary: "Include the post-action snapshot.")
}
