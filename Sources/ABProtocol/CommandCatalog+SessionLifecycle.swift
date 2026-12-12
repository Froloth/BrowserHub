/// The descriptors of `session.resume` and `session.relaunch`, used by the session family of the ring in
/// `CommandCatalog+Descriptors`.
extension CommandCatalog {
    static let headlessParameter = CommandParameter(
        "headless", .boolean, isRequired: false, summary: "False shows a browser window. A new session runs headless.")

    static let sessionResumeDescriptor = CommandDescriptor(
        method: .sessionResume, summary: "Reopen a session from its journal: profile, policy, mode, and tabs.",
        isMutating: true,
        parameters: [
            sessionParameter,
            CommandParameter(
                "headless", .boolean, isRequired: false,
                summary: "Browser mode to resume in. Defaults to the recorded mode.")
        ])

    static let sessionRelaunchDescriptor = CommandDescriptor(
        method: .sessionRelaunch,
        summary: "Restart the session's browser on the same profile, keeping cookies and tabs.",
        isMutating: true,
        parameters: [
            sessionParameter,
            CommandParameter(
                "headless", .boolean, isRequired: false,
                summary: "Browser mode to relaunch in. Defaults to the current mode.")
        ])
}
