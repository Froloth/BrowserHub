/// The descriptors of the control lease commands: the family of the ring in `CommandCatalog+Descriptors`
/// between the tab and the dialog commands.
extension CommandCatalog {
    static func controlDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .controlStatus: controlStatusDescriptor
        case .controlRequestHuman: controlRequestHumanDescriptor
        case .controlTakeover: controlTakeoverDescriptor
        case .controlHandback: controlHandbackDescriptor
        case .controlWaitHumanDone: controlWaitHumanDoneDescriptor
        case .controlHumanInput: controlHumanInputDescriptor
        case .hello, .daemonStatus, .daemonStop, .sessionOpen, .sessionList, .sessionClose, .pageOpen, .pageSnapshot,
            .pageClick, .pageFill, .pageType, .pagePress, .pageWait, .pageEval, .pageScreenshot, .pageGet, .pageBack,
            .pageForward, .pageReload, .tabList, .tabNew, .tabSwitch, .tabClose, .dialogStatus, .dialogAccept,
            .dialogDismiss, .cookieList, .cookieSet, .cookieDelete, .cookieClear, .storageList, .storageGet,
            .storageSet, .storageDelete, .storageClear, .downloadList, .downloadWait, .pageUpload, .pagePDF,
            .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture,
            .routeAdd, .routeList, .routeRemove, .routeClear,
            .emulateViewport, .emulateUserAgent, .emulateReset, .eventsList, .eventsSubscribe,
            .sessionResume, .sessionRelaunch, .sessionConnect, .pageScreencast, .networkHar, .traceStart, .traceStop,
            .recordStart, .recordStop, .recordStatus, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            dialogDescriptor(for: method)
        }
    }

    /// Mutating commands a person's lease does not hold back: the lease commands decide for themselves,
    /// and closing a session or stopping the daemon must always work.
    public static let leaseExemptMethods: Set<RPCMethod> = [
        .controlRequestHuman, .controlTakeover, .controlHandback, .controlHumanInput, .sessionOpen, .sessionClose,
        .daemonStop
    ]

    /// Commands that act inside the page. A gate that waits for a person refuses them.
    public static let pageActingMethods: Set<RPCMethod> = [
        .pageClick, .pageFill, .pageType, .pagePress, .pageEval, .pageUpload, .pageHover, .pageSelect, .pageDrag,
        .pageScroll
    ]

    private static let ownerParameter = CommandParameter(
        "owner", .string, isRequired: false,
        summary: "Owner token of the person in control: 1 to 64 letters, digits, dot, underscore, or hyphen.")

    private static let controlStatusDescriptor = CommandDescriptor(
        method: .controlStatus, summary: "Show who controls the session: the agent or a person.",
        isMutating: false, parameters: [sessionParameter, ownerParameter])
    private static let controlRequestHumanDescriptor = CommandDescriptor(
        method: .controlRequestHuman, summary: "Ask a person to take control of the session.", isMutating: true,
        parameters: [
            sessionParameter,
            CommandParameter("reason", .string, isRequired: false, summary: "Why a person is needed.")
        ])
    private static let controlTakeoverDescriptor = CommandDescriptor(
        method: .controlTakeover, summary: "Give control of the session to a person.", isMutating: true,
        parameters: [
            sessionParameter,
            ownerParameter,
            CommandParameter(
                "headed", .boolean, isRequired: false,
                summary: "Relaunch a headless session with a browser window first.")
        ])
    private static let controlHandbackDescriptor = CommandDescriptor(
        method: .controlHandback, summary: "Return control of the session to the agent and clear element refs.",
        isMutating: true,
        parameters: [
            sessionParameter,
            ownerParameter,
            CommandParameter(
                "force", .boolean, isRequired: false,
                summary: "Release the lease whoever holds it, to recover one left behind.")
        ])
    private static let controlWaitHumanDoneDescriptor = CommandDescriptor(
        method: .controlWaitHumanDone, summary: "Wait until the agent controls the session again.",
        isMutating: false, parameters: [sessionParameter, timeoutParameter])
    private static let controlHumanInputDescriptor = CommandDescriptor(
        method: .controlHumanInput, summary: "Run one action of the person who holds the control lease.",
        isMutating: true,
        parameters: [
            sessionParameter,
            CommandParameter("owner", .string, summary: "Owner token given at takeover."),
            CommandParameter(
                "action", .string,
                summary: "click, fill, type, press, navigate, back, forward, reload, tabSwitch, mouseClick, " +
                    "mouseScroll, select, insertText, mouseMove, or mouseDrag."),
            tabParameter,
            CommandParameter("target", .string, isRequired: false, summary: "Target \(targetForms)."),
            CommandParameter(
                "text", .string, isRequired: false,
                summary: "Text for fill, type, and insertText. Never logged or broadcast."),
            CommandParameter("key", .string, isRequired: false, summary: "Key name or combination for press."),
            CommandParameter("url", .string, isRequired: false, summary: "URL for navigate."),
            CommandParameter(
                "x", .number, isRequired: false,
                summary: "Viewport X coordinate in CSS pixels for mouseClick, mouseScroll, mouseMove, and mouseDrag."),
            CommandParameter(
                "y", .number, isRequired: false,
                summary: "Viewport Y coordinate in CSS pixels for mouseClick, mouseScroll, mouseMove, and mouseDrag."),
            CommandParameter(
                "deltaY", .number, isRequired: false,
                summary: "Vertical wheel delta in CSS pixels for mouseScroll."),
            timeoutParameter
        ] + humanInputPointerParameters)

    /// The optional parameters added after schema v1 was first frozen; they stay at the end of the list.
    private static let humanInputPointerParameters = [
        CommandParameter(
            "values", .stringList, isRequired: false,
            summary: "Option values or labels for select. Never logged or broadcast."),
        CommandParameter(
            "button", .string, isRequired: false, summary: "Mouse button for mouseClick: left, middle, or right."),
        CommandParameter(
            "clickCount", .integer, isRequired: false, summary: "Number of clicks for mouseClick: 1 or 2."),
        CommandParameter(
            "toX", .number, isRequired: false, summary: "Viewport X coordinate in CSS pixels where mouseDrag ends."),
        CommandParameter(
            "toY", .number, isRequired: false, summary: "Viewport Y coordinate in CSS pixels where mouseDrag ends.")
    ]
}
