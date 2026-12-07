/// The descriptors of the dialog commands, as one more family of the ring in `CommandCatalog+Descriptors`.
extension CommandCatalog {
    static func dialogDescriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .dialogStatus: dialogStatusDescriptor
        case .dialogAccept: dialogAcceptDescriptor
        case .dialogDismiss: dialogDismissDescriptor
        case .hello, .daemonStatus, .daemonStop, .sessionOpen, .sessionList, .sessionClose, .pageOpen, .pageSnapshot,
            .pageClick, .pageFill, .pageType, .pagePress, .pageWait, .pageEval, .pageScreenshot, .pageGet, .pageBack,
            .pageForward, .pageReload, .tabList, .tabNew, .tabSwitch, .tabClose:
            daemonDescriptor(for: method)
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
}
