/// The descriptor registries, grouped by command family. Each family maps its methods to descriptors.
extension CommandCatalog {
    static let registry: [RPCMethod: CommandDescriptor] = daemonDescriptors
        .merging(sessionDescriptors) { first, _ in first }
        .merging(pageDescriptors) { first, _ in first }
        .merging(tabDescriptors) { first, _ in first }

    static let daemonDescriptors = descriptors([
        CommandDescriptor(
            method: .hello, summary: "Start a connection and compare versions.", isMutating: false,
            parameters: [
                CommandParameter("protocolVersion", .integer, summary: "Protocol version the client speaks."),
                CommandParameter("clientBuild", .string, summary: "Build identity of the client.")
            ]),
        CommandDescriptor(
            method: .daemonStatus, summary: "Show whether the daemon is running.", isMutating: false,
            parameters: []),
        CommandDescriptor(
            method: .daemonStop, summary: "Close every session and stop the daemon.", isMutating: true,
            parameters: [])
    ])

    static let sessionDescriptors = descriptors([
        CommandDescriptor(
            method: .sessionOpen, summary: "Start the session's browser, or reuse it.", isMutating: true,
            parameters: [
                sessionParameter,
                CommandParameter(
                    "profile", .string, isRequired: false,
                    summary: "Named profile that outlives the session. Without it the profile is deleted on close.")
            ]),
        CommandDescriptor(method: .sessionList, summary: "List live sessions.", isMutating: false, parameters: []),
        CommandDescriptor(
            method: .sessionClose, summary: "Close the session and its browser.", isMutating: true,
            parameters: [sessionParameter])
    ])

    static let pageDescriptors = descriptors(pageNavigationDescriptors + pageActionDescriptors + pageQueryDescriptors)

    static let tabDescriptors = descriptors([
        CommandDescriptor(
            method: .tabList, summary: "List open tabs in the session.", isMutating: false,
            parameters: [sessionParameter]),
        CommandDescriptor(
            method: .tabNew, summary: "Open a new tab and make it active.", isMutating: true,
            parameters: [
                sessionParameter,
                CommandParameter(
                    "url", .string, isRequired: false,
                    summary: "Optional URL to open (http, https, or about:blank)."),
                timeoutParameter
            ]),
        CommandDescriptor(
            method: .tabSwitch, summary: "Switch the active tab in the session.", isMutating: true,
            parameters: [
                sessionParameter,
                CommandParameter(
                    "tab", .string, isRequired: true, summary: "Tab identifier to make active, such as t2.")
            ]),
        CommandDescriptor(
            method: .tabClose, summary: "Close a tab in the session.", isMutating: true,
            parameters: [sessionParameter, tabParameter])
    ])

    private static let pageNavigationDescriptors = [
        CommandDescriptor(
            method: .pageOpen, summary: "Navigate a tab to a URL.", isMutating: true,
            parameters: [
                sessionParameter,
                tabParameter,
                CommandParameter("url", .string, summary: "URL to open (http, https, or about:blank)."),
                timeoutParameter
            ]),
        CommandDescriptor(
            method: .pageBack, summary: "Navigate back in session history.", isMutating: true,
            parameters: [sessionParameter, tabParameter, timeoutParameter]),
        CommandDescriptor(
            method: .pageForward, summary: "Navigate forward in session history.", isMutating: true,
            parameters: [sessionParameter, tabParameter, timeoutParameter]),
        CommandDescriptor(
            method: .pageReload, summary: "Reload the current page.", isMutating: true,
            parameters: [sessionParameter, tabParameter, timeoutParameter])
    ]

    private static let pageActionDescriptors = [
        CommandDescriptor(
            method: .pageClick, summary: "Click an element.", isMutating: true,
            parameters: [
                sessionParameter,
                tabParameter,
                targetParameter,
                CommandParameter(
                    "button", .string, isRequired: false, summary: "Mouse button: left, middle, or right."),
                CommandParameter("doubleClick", .boolean, isRequired: false, summary: "Perform a double click."),
                expectedGenerationParameter,
                includeSnapshotParameter,
                timeoutParameter
            ]),
        CommandDescriptor(
            method: .pageFill, summary: "Clear and fill an editable element or select option.", isMutating: true,
            parameters: [
                sessionParameter,
                tabParameter,
                targetParameter,
                CommandParameter("value", .string, summary: "Text value or option to fill."),
                expectedGenerationParameter,
                includeSnapshotParameter,
                timeoutParameter
            ]),
        CommandDescriptor(
            method: .pageType, summary: "Type text into an element one character at a time.", isMutating: true,
            parameters: [
                sessionParameter,
                tabParameter,
                targetParameter,
                CommandParameter("text", .string, summary: "Text to type."),
                expectedGenerationParameter,
                includeSnapshotParameter,
                timeoutParameter
            ]),
        CommandDescriptor(
            method: .pagePress, summary: "Press a key or key combination.", isMutating: true,
            parameters: [
                sessionParameter,
                tabParameter,
                CommandParameter("key", .string, summary: "Key name or combination, such as Enter or Shift+Tab."),
                CommandParameter(
                    "target", .string, isRequired: false,
                    summary: "Optional target @eN ref or css=<selector> to focus first."),
                expectedGenerationParameter,
                includeSnapshotParameter,
                timeoutParameter
            ]),
        CommandDescriptor(
            method: .pageEval, summary: "Evaluate a JavaScript expression in the page.", isMutating: true,
            parameters: [
                sessionParameter,
                tabParameter,
                CommandParameter("expression", .string, summary: "JavaScript expression to evaluate."),
                timeoutParameter
            ])
    ]

    private static let pageQueryDescriptors = [
        CommandDescriptor(
            method: .pageSnapshot, summary: "Capture the semantic accessibility tree with element refs.",
            isMutating: false,
            parameters: [
                sessionParameter,
                tabParameter,
                CommandParameter(
                    "mode", .string, isRequired: false, summary: "Snapshot mode: interactive or full.")
            ]),
        pageWaitDescriptor,
        CommandDescriptor(
            method: .pageScreenshot, summary: "Capture a PNG screenshot of the page.", isMutating: false,
            parameters: [
                sessionParameter,
                tabParameter,
                CommandParameter("outputPath", .string, isRequired: false, summary: "Destination PNG file path."),
                CommandParameter("fullPage", .boolean, isRequired: false, summary: "Capture beyond the viewport."),
                CommandParameter(
                    "inline", .boolean, isRequired: false,
                    summary: "Return base64 image data inline instead of a file path.")
            ]),
        CommandDescriptor(
            method: .pageGet, summary: "Read a property of the page or an element.", isMutating: false,
            parameters: [
                sessionParameter,
                tabParameter,
                CommandParameter(
                    "property", .string,
                    summary: "Property name: url, title, text, value, html, attr, or count."),
                CommandParameter(
                    "target", .string, isRequired: false, summary: "Target @eN ref or css=<selector>."),
                CommandParameter(
                    "attribute", .string, isRequired: false, summary: "Attribute name when property is attr."),
                expectedGenerationParameter
            ])
    ]

    private static let pageWaitDescriptor = CommandDescriptor(
        method: .pageWait, summary: "Wait for an element state, text, URL, load, or predicate.", isMutating: false,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter(
                "target", .string, isRequired: false, summary: "Optional target @eN ref or css=<selector>."),
            CommandParameter(
                "state", .string, isRequired: false,
                summary: "Expected target state: visible, attached, hidden, or detached."),
            CommandParameter(
                "text", .string, isRequired: false, summary: "Text substring to wait for in the page."),
            CommandParameter("url", .string, isRequired: false, summary: "URL substring to wait for."),
            CommandParameter("load", .boolean, isRequired: false, summary: "Wait for document load completion."),
            CommandParameter(
                "fn", .string, isRequired: false,
                summary: "JavaScript predicate expression returning truthy when done."),
            timeoutParameter
        ])

    private static let sessionParameter = CommandParameter("session", .string, summary: "Session name.")
    private static let tabParameter = CommandParameter(
        "tab", .string, isRequired: false, summary: "Target tab identifier, such as t1. Defaults to the active tab.")
    private static let targetParameter = CommandParameter(
        "target", .string, summary: "Target @eN ref or css=<selector>.")
    private static let timeoutParameter = CommandParameter(
        "timeoutMs", .integer, isRequired: false, summary: "Timeout in milliseconds.")
    private static let expectedGenerationParameter = CommandParameter(
        "expectedGeneration", .integer, isRequired: false, summary: "Expected snapshot generation.")
    private static let includeSnapshotParameter = CommandParameter(
        "includeSnapshot", .boolean, isRequired: false, summary: "Include the post-action snapshot.")

    private static func descriptors(_ list: [CommandDescriptor]) -> [RPCMethod: CommandDescriptor] {
        Dictionary(list.map { ($0.method, $0) }) { first, _ in first }
    }
}
