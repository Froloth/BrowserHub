public import ABCore

public struct CommandParameter: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case string
        case integer
        case boolean
        /// Any JSON number, such as a scale factor.
        case number
        /// An array of strings.
        case stringList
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

    /// Every switch on the way is exhaustive, so a new `RPCMethod` without a descriptor does not compile.
    public static func descriptor(for method: RPCMethod) -> CommandDescriptor {
        daemonDescriptor(for: method)
    }

    /// Checks the shape of request params: an object with no unknown key, every required parameter
    /// present, and every value of the declared kind. Value rules, such as the alphabet of a session
    /// name, are checked when the params are decoded.
    public static func validate(_ params: JSONValue?, for method: RPCMethod) throws(ABError) {
        let descriptor = descriptor(for: method)
        let object = try paramsObject(params, for: method)
        try rejectUnknownKeys(in: object, descriptor: descriptor)
        for parameter in descriptor.parameters {
            try check(parameter, in: object, for: method)
        }
    }

    private static func paramsObject(
        _ params: JSONValue?,
        for method: RPCMethod
    ) throws(ABError) -> [String: JSONValue] {
        switch params {
        case nil, .null:
            return [:]
        case .object(let value):
            return value
        default:
            throw ABError(.invalidArguments, "params of \(method.rawValue) must be an object")
        }
    }

    private static func rejectUnknownKeys(
        in object: [String: JSONValue],
        descriptor: CommandDescriptor
    ) throws(ABError) {
        let names = Set(descriptor.parameters.map(\.name))
        guard let unknown = object.keys.sorted().first(where: { !names.contains($0) }) else { return }
        throw ABError(
            .invalidArguments, "\(descriptor.method.rawValue) has no parameter named \(unknown.prefix(64))",
            hint: descriptor.parameters.isEmpty
                ? "this command takes no parameters"
                : "parameters: " + descriptor.parameters.map(\.name).joined(separator: ", "))
    }

    private static func check(
        _ parameter: CommandParameter,
        in object: [String: JSONValue],
        for method: RPCMethod
    ) throws(ABError) {
        guard let value = object[parameter.name], value != .null else {
            if parameter.isRequired {
                throw ABError(
                    .invalidArguments, "\(method.rawValue) requires the parameter \(parameter.name)",
                    details: ["parameter": .string(parameter.name)])
            }
            return
        }
        guard parameter.kind.matches(value) else {
            throw ABError(
                .invalidArguments,
                "the parameter \(parameter.name) of \(method.rawValue) must be \(parameter.kind.label)",
                details: ["parameter": .string(parameter.name)])
        }
    }
}

extension CommandParameter.Kind {
    var label: String {
        switch self {
        case .string: "a string"
        case .integer: "a whole number"
        case .boolean: "a boolean"
        case .number: "a number"
        case .stringList: "a list of strings"
        }
    }

    func matches(_ value: JSONValue) -> Bool {
        switch self {
        case .string: value.stringValue != nil
        case .integer: value.intValue != nil
        case .boolean: value.boolValue != nil
        case .number: if case .number = value { true } else { false }
        case .stringList: value.arrayValue?.allSatisfy { $0.stringValue != nil } ?? false
        }
    }
}
