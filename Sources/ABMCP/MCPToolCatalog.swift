public import ABCore
public import ABProtocol

/// The MCP tools, generated one to one from `CommandCatalog`: a new `RPCMethod` becomes a tool without
/// any change here.
public enum MCPToolCatalog {
    /// Methods that are not tools: `hello` belongs to the daemon wire protocol, and `events.subscribe`
    /// streams without end, which a tool call cannot.
    public static let excludedMethods: Set<RPCMethod> = [.hello, .eventsSubscribe]

    /// The descriptors that become tools, in catalog order.
    public static var descriptors: [CommandDescriptor] {
        CommandCatalog.all.filter { !excludedMethods.contains($0.method) }
    }

    private static let methodsByToolName: [String: RPCMethod] = Dictionary(
        uniqueKeysWithValues: descriptors.map { (toolName(for: $0.method), $0.method) })

    /// `page.open` becomes `page_open`: MCP clients accept only `[A-Za-z0-9_-]` in tool names.
    public static func toolName(for method: RPCMethod) -> String {
        String(method.rawValue.map { $0 == "." ? "_" : $0 })
    }

    /// The method behind a tool name, or nil when there is no such tool.
    public static func method(forTool name: String) -> RPCMethod? {
        methodsByToolName[name]
    }

    /// Every tool definition for `tools/list`.
    public static func tools() -> [JSONValue] {
        descriptors.map(tool)
    }

    static func tool(_ descriptor: CommandDescriptor) -> JSONValue {
        [
            "name": .string(toolName(for: descriptor.method)),
            "title": .string(descriptor.method.rawValue),
            "description": .string(descriptor.summary),
            "inputSchema": inputSchema(descriptor.parameters),
            "annotations": [
                "readOnlyHint": .bool(!descriptor.isMutating),
                "openWorldHint": true
            ]
        ]
    }

    /// A JSON Schema object with the same rules `CommandCatalog.validate` applies: known keys only,
    /// required keys present, and each value of its kind.
    static func inputSchema(_ parameters: [CommandParameter]) -> JSONValue {
        var properties: [String: JSONValue] = [:]
        for parameter in parameters {
            var property = schema(of: parameter.kind)
            property["description"] = .string(parameter.summary)
            properties[parameter.name] = .object(property)
        }
        var schema: [String: JSONValue] = [
            "type": "object",
            "properties": .object(properties),
            "additionalProperties": false
        ]
        let required = parameters.filter(\.isRequired).map { JSONValue.string($0.name) }
        if !required.isEmpty {
            schema["required"] = .array(required)
        }
        return .object(schema)
    }

    private static func schema(of kind: CommandParameter.Kind) -> [String: JSONValue] {
        switch kind {
        case .string: ["type": "string"]
        case .integer: ["type": "integer"]
        case .boolean: ["type": "boolean"]
        case .number: ["type": "number"]
        case .stringList: ["type": "array", "items": ["type": "string"]]
        }
    }
}
