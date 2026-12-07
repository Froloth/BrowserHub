import ABCore
import ABTUI
import TerminalUI
import Testing

@Suite struct BrowserTUIBootstrapTests {
    @Test func bootstrapViewRendersSessionHeader() async {
        let renderer = await TestRenderer.start(
            BrowserTUIBootstrapView(session: .default),
            size: TerminalSize(width: 80, height: 24)
        )
        let rendered = await renderer.text
        await renderer.shutdown()
        #expect(rendered.contains("agent-browser · default"))
    }
}
