import ABCore
import ABMCP
import ABProtocol
import ArgumentParser
import Foundation

/// `froloth-browser schema`: the frozen v1 contract of the CLI, the daemon methods, and the MCP tools.
///
/// The text form is canonical JSON (sorted keys, two-space indent, one trailing line break) and is
/// committed as `Tests/Fixtures/schema-v1.json`; a change to it is a contract change.
struct SchemaCommand: ABCommand {
    static let configuration = CommandConfiguration(
        commandName: "schema",
        abstract: "Emit the canonical CLI and MCP schema JSON document."
    )
    static let commandName = "schema"
    @OptionGroup var options: GlobalOptions

    func execute(_ context: CommandContext) async throws(ABError) -> CommandOutput {
        _ = context
        await Task.yield()
        let document = SchemaDocument.current()
        return try CommandOutput(document, text: try document.canonicalText())
    }
}

/// The schema document. Field names are part of the frozen contract.
struct SchemaDocument: Encodable {
    struct Envelope: Encodable {
        var v: Int
        var fields: [String]
        var errorFields: [String]
    }

    struct ExitCodeEntry: Encodable {
        var name: String
        var code: Int32
    }

    struct ErrorCodeEntry: Encodable {
        var code: String
        var exitCode: Int32
    }

    struct Parameter: Encodable {
        var name: String
        var kind: String
        var required: Bool
        var summary: String
    }

    struct Command: Encodable {
        var method: String
        var summary: String
        var mutating: Bool
        /// The MCP tool name, or nil for a method that is not a tool.
        var mcpTool: String?
        var parameters: [Parameter]
    }

    static let schemaVersion = 1

    var schemaVersion: Int
    var protocolVersion: Int
    var envelope: Envelope
    var exitCodes: [ExitCodeEntry]
    var errorCodes: [ErrorCodeEntry]
    var commands: [Command]
    var mcpTools: [JSONValue]

    static func current() -> Self {
        Self(
            schemaVersion: schemaVersion,
            protocolVersion: ProtocolVersion.current,
            envelope: Envelope(
                v: CLIEnvelope.schemaVersion, fields: ["v", "ok", "command", "data", "error"],
                errorFields: ["code", "message", "hint", "retryable", "details"]),
            exitCodes: ExitCode.allCases.map { ExitCodeEntry(name: "\($0)", code: $0.rawValue) },
            errorCodes: ErrorCode.allCases.map { ErrorCodeEntry(code: $0.rawValue, exitCode: $0.exitCode.rawValue) },
            commands: CommandCatalog.all.map(command),
            mcpTools: MCPToolCatalog.tools())
    }

    private static func command(_ descriptor: CommandDescriptor) -> Command {
        let isTool = !MCPToolCatalog.excludedMethods.contains(descriptor.method)
        return Command(
            method: descriptor.method.rawValue, summary: descriptor.summary, mutating: descriptor.isMutating,
            mcpTool: isTool ? MCPToolCatalog.toolName(for: descriptor.method) : nil,
            parameters: descriptor.parameters.map { parameter in
                Parameter(
                    name: parameter.name, kind: kindName(parameter.kind), required: parameter.isRequired,
                    summary: parameter.summary)
            })
    }

    static func kindName(_ kind: CommandParameter.Kind) -> String {
        switch kind {
        case .string: "string"
        case .integer: "integer"
        case .boolean: "boolean"
        case .number: "number"
        case .stringList: "stringList"
        }
    }

    /// Sorted keys, two-space indent, `"key": value`, `[]` and `{}` for empty containers, and a trailing
    /// line break. Written by hand so every platform's Foundation gives the same bytes.
    func canonicalText() throws(ABError) -> String {
        let value: JSONValue
        do {
            value = try JSONValue(encoding: self)
        } catch {
            throw ABError(.internalError, "cannot encode the schema document")
        }
        var text = ""
        try Self.write(value, indent: "", into: &text)
        return text + "\n"
    }

    private static func write(_ value: JSONValue, indent: String, into text: inout String) throws(ABError) {
        let inner = indent + "  "
        switch value {
        case .array(let items) where !items.isEmpty:
            text += "[\n"
            for (index, item) in items.enumerated() {
                text += inner
                try write(item, indent: inner, into: &text)
                text += index == items.count - 1 ? "\n" : ",\n"
            }
            text += indent + "]"
        case .object(let members) where !members.isEmpty:
            text += "{\n"
            let keys = members.keys.sorted()
            for (index, key) in keys.enumerated() {
                text += inner + (try scalar(.string(key))) + ": "
                try write(members[key] ?? .null, indent: inner, into: &text)
                text += index == keys.count - 1 ? "\n" : ",\n"
            }
            text += indent + "}"
        default:
            text += try scalar(value)
        }
    }

    /// One compact value: a scalar, `[]`, or `{}`.
    private static func scalar(_ value: JSONValue) throws(ABError) -> String {
        guard let bytes = try? JSONCoding.encode(value), let text = String(bytes: bytes, encoding: .utf8) else {
            throw ABError(.internalError, "cannot encode the schema document")
        }
        return text
    }
}
