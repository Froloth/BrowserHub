import ABCore
import ABProtocol
import Testing

@testable import ABMCP

/// The hover, select, drag and scroll commands are published as MCP tools straight from the catalog.
@Suite struct MCPAdvancedActionToolTests {
    private static let tools: [(RPCMethod, String)] = [
        (.pageHover, "page_hover"), (.pageSelect, "page_select"), (.pageDrag, "page_drag"),
        (.pageScroll, "page_scroll")
    ]

    @Test func theFourActionsAreListedAsToolsUnderTheirCatalogNames() async throws {
        let reply = try await MCPServerTests.ask(MCPServerTests.server(), try MCPServerTests.request(1, "tools/list"))
        let listed = try #require(reply?["result"]?["tools"]?.arrayValue)
        let names = listed.compactMap { $0["name"]?.stringValue }
        // Tools follow the append-only method order: `console_capture` came after the four actions.
        #expect(Array(names.suffix(5).prefix(4)) == Self.tools.map(\.1))
        #expect(names.last == "console_capture")
        for (method, name) in Self.tools {
            #expect(MCPToolCatalog.toolName(for: method) == name)
            #expect(MCPToolCatalog.method(forTool: name) == method)
            let tool = try #require(listed.first { $0["name"]?.stringValue == name })
            #expect(tool["title"]?.stringValue == method.rawValue)
            #expect(tool["description"]?.stringValue == CommandCatalog.descriptor(for: method).summary)
            #expect(tool["annotations"]?["readOnlyHint"] == false)
            #expect(tool["inputSchema"]?["additionalProperties"] == false)
        }
    }

    @Test func theSchemasNameTheRequiredAndTypedParameters() {
        let select = MCPToolCatalog.tool(CommandCatalog.descriptor(for: .pageSelect))["inputSchema"]
        #expect(select?["required"] == ["session", "target", "values"])
        #expect(select?["properties"]?["values"]?["type"] == "array")
        #expect(select?["properties"]?["values"]?["items"] == ["type": "string"])

        let drag = MCPToolCatalog.tool(CommandCatalog.descriptor(for: .pageDrag))["inputSchema"]
        #expect(drag?["required"] == ["session", "source", "destination"])
        #expect(drag?["properties"]?["source"]?["type"] == "string")
        #expect(drag?["properties"]?["target"] == nil)

        let scroll = MCPToolCatalog.tool(CommandCatalog.descriptor(for: .pageScroll))["inputSchema"]
        #expect(scroll?["required"] == ["session"])
        for name in ["x", "y", "deltaX", "deltaY"] {
            #expect(scroll?["properties"]?[name]?["type"] == "number", "\(name)")
        }
        #expect(scroll?["properties"]?["target"]?["type"] == "string")

        let hover = MCPToolCatalog.tool(CommandCatalog.descriptor(for: .pageHover))["inputSchema"]
        #expect(hover?["required"] == ["session", "target"])

        let human = MCPToolCatalog.tool(CommandCatalog.descriptor(for: .controlHumanInput))["inputSchema"]
        #expect(human?["required"] == ["session", "owner", "action"])
        #expect(human?["properties"]?["values"]?["type"] == "array")
        #expect(human?["properties"]?["clickCount"]?["type"] == "integer")
        #expect(human?["properties"]?["button"]?["type"] == "string")
        for name in ["toX", "toY"] {
            #expect(human?["properties"]?[name]?["type"] == "number", "\(name)")
        }
    }
}
