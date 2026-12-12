/// The descriptors of the download, upload, and PDF commands: the last family of the ring in
/// `CommandCatalog+Descriptors`.
extension CommandCatalog {
    static func transferDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .downloadList: downloadListDescriptor
        case .downloadWait: downloadWaitDescriptor
        case .pageUpload: pageUploadDescriptor
        case .pagePDF: pagePDFDescriptor
        case .hello, .daemonStatus, .daemonStop, .sessionOpen, .sessionList, .sessionClose, .pageOpen, .pageSnapshot,
            .pageClick, .pageFill, .pageType, .pagePress, .pageWait, .pageEval, .pageScreenshot, .pageGet, .pageBack,
            .pageForward, .pageReload, .tabList, .tabNew, .tabSwitch, .tabClose, .dialogStatus, .dialogAccept,
            .dialogDismiss, .cookieList, .cookieSet, .cookieDelete, .cookieClear, .storageList, .storageGet,
            .storageSet, .storageDelete, .storageClear,
            .networkList, .networkClear, .consoleList, .consoleClear, .consoleCapture,
            .routeAdd, .routeList, .routeRemove, .routeClear,
            .emulateViewport, .emulateUserAgent, .emulateReset, .eventsList, .eventsSubscribe,
            .sessionResume, .sessionRelaunch, .sessionConnect,
            .controlStatus, .controlRequestHuman, .controlTakeover, .controlHandback, .controlWaitHumanDone,
            .controlHumanInput, .pageScreencast, .networkHar, .traceStart, .traceStop, .recordStart, .recordStop,
            .recordStatus, .pageHover, .pageSelect, .pageDrag, .pageScroll:
            telemetryDescriptor(for: method)
        }
    }

    private static let downloadListDescriptor = CommandDescriptor(
        method: .downloadList, summary: "List the downloads of the session.", isMutating: false,
        parameters: [sessionParameter, tabParameter])
    private static let downloadWaitDescriptor = CommandDescriptor(
        method: .downloadWait, summary: "Wait for the next download to finish.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            timeoutParameter,
            CommandParameter(
                "saveAs", .string, isRequired: false, summary: "Absolute path the finished file is moved to.")
        ])
    private static let pageUploadDescriptor = CommandDescriptor(
        method: .pageUpload, summary: "Set the files of a file input.", isMutating: true,
        parameters: [
            sessionParameter,
            tabParameter,
            targetParameter,
            CommandParameter("files", .stringList, summary: "Absolute paths of readable regular files."),
            expectedGenerationParameter,
            timeoutParameter
        ])
    private static let pagePDFDescriptor = CommandDescriptor(
        method: .pagePDF, summary: "Print the page to a PDF file.", isMutating: false,
        parameters: [
            sessionParameter,
            tabParameter,
            CommandParameter("outputPath", .string, isRequired: false, summary: "Destination PDF file path."),
            CommandParameter("landscape", .boolean, isRequired: false, summary: "Use landscape orientation."),
            CommandParameter("background", .boolean, isRequired: false, summary: "Print background graphics."),
            CommandParameter(
                "inline", .boolean, isRequired: false, summary: "Also return the PDF bytes in base64.")
        ])
}
