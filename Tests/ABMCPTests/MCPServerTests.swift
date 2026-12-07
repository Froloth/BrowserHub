import ABMCP
import Testing

@Suite struct MCPBootstrapTests {
    @Test func moduleLoads() {
        _ = MCPBootstrap.self
    }
}
