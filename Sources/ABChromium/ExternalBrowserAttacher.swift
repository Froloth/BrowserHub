internal import ABCDP
public import ABCore
public import NIOPosix

/// Attaches to a browser that was started elsewhere with `--remote-debugging-port`.
///
/// The result is a `ChromiumBrowser` without a process: this program did not start the browser, so it
/// never sends `Browser.close` to it or signals it. Closing it only closes the WebSocket.
public enum ExternalBrowserAttacher {
    /// Resolves `endpoint` (see `DevToolsEndpoint.parse`), opens the WebSocket, and returns once the
    /// browser has answered `Browser.getVersion`.
    public static func connect(
        endpoint: String,
        group: MultiThreadedEventLoopGroup,
        timeout: Duration = .seconds(15)
    ) async throws(ABError) -> ChromiumBrowser {
        let parsed = try DevToolsEndpoint.parse(endpoint)
        do {
            return try await withDeadline(timeout, clock: ContinuousClock(), what: "connecting to the browser") {
                try await attach(parsed, group: group)
            }
        } catch let error as ABError {
            throw error
        } catch {
            throw ABError(.engineError, "cannot attach to the browser at \(endpoint.prefix(128)): \(error)")
        }
    }

    private static func attach(
        _ endpoint: DevToolsEndpoint,
        group: MultiThreadedEventLoopGroup
    ) async throws(ABError) -> ChromiumBrowser {
        let url = try await DevToolsEndpointResolver.resolve(endpoint, group: group)
        let transport = try await WebSocketTransport.connect(to: url, group: group)
        let connection = CDPConnection(transport: transport)
        // Started at once: closing a started connection is what releases the socket.
        await connection.start()
        let result: JSONValue
        do {
            result = try await connection.send("Browser.getVersion")
        } catch {
            await connection.close()
            throw ABError(.engineError, "the browser at \(url) did not answer Browser.getVersion: \(error)")
        }
        guard let product = result["product"]?.stringValue,
            let protocolVersion = result["protocolVersion"]?.stringValue
        else {
            await connection.close()
            throw ABError(.engineError, "Browser.getVersion returned an unexpected result")
        }
        let userAgent = result["userAgent"]?.stringValue ?? ""
        return ChromiumBrowser(
            connection: connection,
            process: nil,
            version: BrowserVersion(product: product, protocolVersion: protocolVersion, userAgent: userAgent),
            // Headless Chromium names itself in its user agent; nothing else reports the mode.
            headless: userAgent.contains("Headless"),
            userDataDirectory: ""
        )
    }
}
