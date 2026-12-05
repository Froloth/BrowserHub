public import ABCore

public struct CommandParameter: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case string
        case integer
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
        }
    }

    private static let sessionParameter = CommandParameter("session", .string, summary: "Session name.")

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
        }
    }
}
