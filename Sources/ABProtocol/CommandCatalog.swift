public import ABCore

public struct CommandParameter: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case string
        case integer
        case boolean
    }

    public var name: String
    public var kind: Kind
    public var isRequired: Bool
    public var summary: String

    public init(_ name: String, _ kind: Kind, isRequired: Bool = true, summary: String) {
        self.name = name
        self.kind = kind
        self.isRequired = isRequired
        self.summary = summary
    }
}

public struct CommandDescriptor: Sendable, Equatable {
    public var method: RPCMethod
    /// One line, shown as the command's help text.
    public var summary: String
    /// True when the command changes browser or daemon state.
    public var isMutating: Bool
    public var parameters: [CommandParameter]
}

/// The one description of every command. The daemon validates request params against it and the CLI
/// takes its help text from it, so the surfaces cannot drift apart.
public enum CommandCatalog {
    public static let all: [CommandDescriptor] = RPCMethod.allCases.map(descriptor)

    public static func descriptor(for method: RPCMethod) -> CommandDescriptor {
        switch method {
        case .hello:
            CommandDescriptor(
                method: method, summary: "Start a connection and compare versions.", isMutating: false,
                parameters: [
                    CommandParameter("protocolVersion", .integer, summary: "Protocol version the client speaks."),
                    CommandParameter("clientBuild", .string, summary: "Build identity of the client."),
                ])
        case .daemonStatus:
            CommandDescriptor(
                method: method, summary: "Show whether the daemon is running.", isMutating: false, parameters: [])
        case .daemonStop:
            CommandDescriptor(
                method: method, summary: "Close every session and stop the daemon.", isMutating: true, parameters: [])
        case .sessionOpen:
            CommandDescriptor(
                method: method, summary: "Start the session's browser, or reuse it.", isMutating: true,
                parameters: [
                    sessionParameter,
                    CommandParameter(
                        "profile", .string, isRequired: false,
                        summary: "Named profile that outlives the session. Without it the profile is deleted on close."),
                ])
        case .sessionList:
            CommandDescriptor(method: method, summary: "List live sessions.", isMutating: false, parameters: [])
        case .sessionClose:
            CommandDescriptor(
                method: method, summary: "Close the session and its browser.", isMutating: true,
                parameters: [sessionParameter])
        case .pageOpen:
            CommandDescriptor(
                method: method, summary: "Navigate a tab to a URL.", isMutating: true,
                parameters: [
                    sessionParameter,
                    tabParameter,
                    CommandParameter("url", .string, summary: "URL to open (http, https, or about:blank)."),
                    timeoutParameter,
                ])
        case .pageSnapshot:
            CommandDescriptor(
                method: method, summary: "Capture the semantic accessibility tree with element refs.", isMutating: false,
                parameters: [
                    sessionParameter,
                    tabParameter,
                    CommandParameter("mode", .string, isRequired: false, summary: "Snapshot mode: interactive or full."),
                ])
        case .pageClick:
            CommandDescriptor(
                method: method, summary: "Click an element.", isMutating: true,
                parameters: [
                    sessionParameter,
                    tabParameter,
                    CommandParameter("target", .string, summary: "Target @eN ref or css=<selector>."),
                    CommandParameter("button", .string, isRequired: false, summary: "Mouse button: left, middle, or right."),
                    CommandParameter("doubleClick", .boolean, isRequired: false, summary: "Perform a double click."),
                    expectedGenerationParameter,
                    includeSnapshotParameter,
                    timeoutParameter,
                ])
        case .pageFill:
            CommandDescriptor(
                method: method, summary: "Clear and fill an editable element or select option.", isMutating: true,
                parameters: [
                    sessionParameter,
                    tabParameter,
                    CommandParameter("target", .string, summary: "Target @eN ref or css=<selector>."),
                    CommandParameter("value", .string, summary: "Text value or option to fill."),
                    expectedGenerationParameter,
                    includeSnapshotParameter,
                    timeoutParameter,
                ])
        case .pageType:
            CommandDescriptor(
                method: method, summary: "Type text into an element one character at a time.", isMutating: true,
                parameters: [
                    sessionParameter,
                    tabParameter,
                    CommandParameter("target", .string, summary: "Target @eN ref or css=<selector>."),
                    CommandParameter("text", .string, summary: "Text to type."),
                    expectedGenerationParameter,
                    includeSnapshotParameter,
                    timeoutParameter,
                ])
        case .pagePress:
            CommandDescriptor(
                method: method, summary: "Press a key or key combination.", isMutating: true,
                parameters: [
                    sessionParameter,
                    tabParameter,
                    CommandParameter("key", .string, summary: "Key name or combination, such as Enter or Shift+Tab."),
                    CommandParameter("target", .string, isRequired: false, summary: "Optional target @eN ref or css=<selector> to focus first."),
                    expectedGenerationParameter,
                    includeSnapshotParameter,
                    timeoutParameter,
                ])
        case .pageWait:
            CommandDescriptor(
                method: method, summary: "Wait for an element state, text, URL, load, or predicate.", isMutating: false,
                parameters: [
                    sessionParameter,
                    tabParameter,
                    CommandParameter("target", .string, isRequired: false, summary: "Optional target @eN ref or css=<selector>."),
                    CommandParameter("state", .string, isRequired: false, summary: "Expected target state: visible, attached, hidden, or detached."),
                    CommandParameter("text", .string, isRequired: false, summary: "Text substring to wait for in the page."),
                    CommandParameter("url", .string, isRequired: false, summary: "URL substring to wait for."),
                    CommandParameter("load", .boolean, isRequired: false, summary: "Wait for document load completion."),
                    CommandParameter("fn", .string, isRequired: false, summary: "JavaScript predicate expression returning truthy when done."),
                    timeoutParameter,
                ])
        case .pageEval:
            CommandDescriptor(
                method: method, summary: "Evaluate a JavaScript expression in the page.", isMutating: true,
                parameters: [
                    sessionParameter,
                    tabParameter,
                    CommandParameter("expression", .string, summary: "JavaScript expression to evaluate."),
                    timeoutParameter,
                ])
        case .pageScreenshot:
            CommandDescriptor(
                method: method, summary: "Capture a PNG screenshot of the page.", isMutating: false,
                parameters: [
                    sessionParameter,
                    tabParameter,
                    CommandParameter("outputPath", .string, isRequired: false, summary: "Destination PNG file path."),
                    CommandParameter("fullPage", .boolean, isRequired: false, summary: "Capture beyond the viewport."),
                    CommandParameter("inline", .boolean, isRequired: false, summary: "Return base64 image data inline instead of a file path."),
                ])
        case .pageGet:
            CommandDescriptor(
                method: method, summary: "Read a property of the page or an element.", isMutating: false,
                parameters: [
                    sessionParameter,
                    tabParameter,
                    CommandParameter("property", .string, summary: "Property name: url, title, text, value, html, attr, or count."),
                    CommandParameter("target", .string, isRequired: false, summary: "Target @eN ref or css=<selector>."),
                    CommandParameter("attribute", .string, isRequired: false, summary: "Attribute name when property is attr."),
                    expectedGenerationParameter,
                ])
        case .pageBack:
            CommandDescriptor(
                method: method, summary: "Navigate back in session history.", isMutating: true,
                parameters: [sessionParameter, tabParameter, timeoutParameter])
        case .pageForward:
            CommandDescriptor(
                method: method, summary: "Navigate forward in session history.", isMutating: true,
                parameters: [sessionParameter, tabParameter, timeoutParameter])
        case .pageReload:
            CommandDescriptor(
                method: method, summary: "Reload the current page.", isMutating: true,
                parameters: [sessionParameter, tabParameter, timeoutParameter])
        case .tabList:
            CommandDescriptor(
                method: method, summary: "List open tabs in the session.", isMutating: false,
                parameters: [sessionParameter])
        case .tabNew:
            CommandDescriptor(
                method: method, summary: "Open a new tab and make it active.", isMutating: true,
                parameters: [
                    sessionParameter,
                    CommandParameter("url", .string, isRequired: false, summary: "Optional URL to open (http, https, or about:blank)."),
                    timeoutParameter,
                ])
        case .tabSwitch:
            CommandDescriptor(
                method: method, summary: "Switch the active tab in the session.", isMutating: true,
                parameters: [
                    sessionParameter,
                    CommandParameter("tab", .string, isRequired: true, summary: "Tab identifier to make active, such as t2."),
                ])
        case .tabClose:
            CommandDescriptor(
                method: method, summary: "Close a tab in the session.", isMutating: true,
                parameters: [sessionParameter, tabParameter])
        }
    }

    private static let sessionParameter = CommandParameter("session", .string, summary: "Session name.")
    private static let tabParameter = CommandParameter(
        "tab", .string, isRequired: false, summary: "Target tab identifier, such as t1. Defaults to the active tab.")
    private static let timeoutParameter = CommandParameter("timeoutMs", .integer, isRequired: false, summary: "Timeout in milliseconds.")
    private static let expectedGenerationParameter = CommandParameter(
        "expectedGeneration", .integer, isRequired: false, summary: "Expected snapshot generation.")
    private static let includeSnapshotParameter = CommandParameter(
        "includeSnapshot", .boolean, isRequired: false, summary: "Include the post-action snapshot.")

    /// Checks the shape of request params: an object with no unknown key, every required parameter
    /// present, and every value of the declared kind. Value rules, such as the alphabet of a session
    /// name, are checked when the params are decoded.
    public static func validate(_ params: JSONValue?, for method: RPCMethod) throws(ABError) {
        let descriptor = descriptor(for: method)
        let object: [String: JSONValue]
        switch params {
        case nil, .null?: object = [:]
        case .object(let value)?: object = value
        default:
            throw ABError(.invalidArguments, "params of \(method.rawValue) must be an object")
        }
        if let unknown = object.keys.sorted().first(where: { key in !descriptor.parameters.contains { $0.name == key } }) {
            throw ABError(
                .invalidArguments, "\(method.rawValue) has no parameter named \(unknown.prefix(64))",
                hint: descriptor.parameters.isEmpty
                    ? "this command takes no parameters"
                    : "parameters: " + descriptor.parameters.map(\.name).joined(separator: ", "))
        }
        for parameter in descriptor.parameters {
            guard let value = object[parameter.name], value != .null else {
                if parameter.isRequired {
                    throw ABError(
                        .invalidArguments, "\(method.rawValue) requires the parameter \(parameter.name)",
                        details: ["parameter": .string(parameter.name)])
                }
                continue
            }
            let matches =
                switch parameter.kind {
                case .string: value.stringValue != nil
                case .integer: value.intValue != nil
                case .boolean: value.boolValue != nil
                }
            guard matches else {
                throw ABError(
                    .invalidArguments, "the parameter \(parameter.name) of \(method.rawValue) must be \(parameter.kind.label)",
                    details: ["parameter": .string(parameter.name)])
            }
        }
    }
}

extension CommandParameter.Kind {
    var label: String {
        switch self {
        case .string: "a string"
        case .integer: "a whole number"
        case .boolean: "a boolean"
        }
    }
}
