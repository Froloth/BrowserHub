import ABCore
import ABProtocol
import Foundation
import Testing

/// `Tests/Fixtures/schema-v1.json` is the frozen v1 contract. These checks fail when the catalog, the exit
/// codes, the error codes, or the protocol version drift from it; `froloth-browser schema` must print the
/// fixture byte for byte (checked end to end).
@Suite struct SchemaFreezeTests {
    static var fixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/schema-v1.json")
    }

    private static func load() throws -> FrozenSchema {
        try JSONCoding.decode(FrozenSchema.self, from: Array(try Data(contentsOf: fixtureURL)))
    }

    private static func kindName(_ kind: CommandParameter.Kind) -> String {
        switch kind {
        case .string: "string"
        case .integer: "integer"
        case .boolean: "boolean"
        case .number: "number"
        case .stringList: "stringList"
        }
    }

    @Test func versionsAndEnvelopeMatchTheFrozenSchema() throws {
        let schema = try Self.load()
        #expect(schema.schemaVersion == 1)
        #expect(schema.protocolVersion == ProtocolVersion.current)
        #expect(schema.envelope.v == CLIEnvelope.schemaVersion)
        #expect(schema.envelope.fields == ["v", "ok", "command", "data", "error"])
        #expect(schema.envelope.errorFields == ["code", "message", "hint", "retryable", "details"])
    }

    @Test func exitAndErrorCodesMatchTheFrozenSchema() throws {
        let schema = try Self.load()
        #expect(schema.exitCodes == ExitCode.allCases.map { FrozenExitCode(name: "\($0)", code: $0.rawValue) })
        #expect(
            schema.errorCodes
                == ErrorCode.allCases.map { FrozenErrorCode(code: $0.rawValue, exitCode: $0.exitCode.rawValue) })
    }

    @Test func everyCatalogCommandMatchesTheFrozenSchema() throws {
        let schema = try Self.load()
        #expect(schema.commands.map(\.method) == CommandCatalog.all.map(\.method.rawValue))
        for (frozen, descriptor) in zip(schema.commands, CommandCatalog.all) {
            #expect(frozen.summary == descriptor.summary, "\(frozen.method)")
            #expect(frozen.mutating == descriptor.isMutating, "\(frozen.method)")
            let parameters = descriptor.parameters.map { parameter in
                FrozenParameter(
                    name: parameter.name, kind: Self.kindName(parameter.kind), required: parameter.isRequired,
                    summary: parameter.summary)
            }
            #expect(frozen.parameters == parameters, "\(frozen.method)")
        }
    }

    @Test func mcpToolsMirrorTheCatalogCommands() throws {
        let schema = try Self.load()
        let toolNames = schema.mcpTools.compactMap { $0["name"]?.stringValue }
        #expect(toolNames == schema.commands.compactMap(\.mcpTool))
        for command in schema.commands {
            let expected = String(command.method.map { $0 == "." ? "_" : $0 })
            let isTool = command.method != RPCMethod.hello.rawValue
                && command.method != RPCMethod.eventsSubscribe.rawValue
            #expect(command.mcpTool == (isTool ? expected : nil), "\(command.method)")
        }
        for tool in schema.mcpTools {
            #expect(tool["inputSchema"]?["additionalProperties"] == false)
        }
    }

    @Test func theFixtureIsCanonicalJSONWithATrailingLineBreak() throws {
        let data = try Data(contentsOf: Self.fixtureURL)
        let text = try #require(String(bytes: data, encoding: .utf8))
        #expect(text.hasSuffix("}\n"))
        #expect(!text.hasSuffix("\n\n"))
        #expect(!text.contains("\" :"))
        // No home-directory path may leak into the contract.
        #expect(!text.contains("/" + "Users" + "/"))
    }
}

private struct FrozenEnvelope: Decodable {
    var v: Int
    var fields: [String]
    var errorFields: [String]
}

private struct FrozenExitCode: Decodable, Equatable {
    var name: String
    var code: Int32
}

private struct FrozenErrorCode: Decodable, Equatable {
    var code: String
    var exitCode: Int32
}

private struct FrozenParameter: Decodable, Equatable {
    var name: String
    var kind: String
    var required: Bool
    var summary: String
}

private struct FrozenCommand: Decodable {
    var method: String
    var summary: String
    var mutating: Bool
    var mcpTool: String?
    var parameters: [FrozenParameter]
}

/// The decoded `schema-v1.json`.
private struct FrozenSchema: Decodable {
    var schemaVersion: Int
    var protocolVersion: Int
    var envelope: FrozenEnvelope
    var exitCodes: [FrozenExitCode]
    var errorCodes: [FrozenErrorCode]
    var commands: [FrozenCommand]
    var mcpTools: [JSONValue]
}
