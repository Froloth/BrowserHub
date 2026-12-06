internal import ABChromium
internal import ABCore
internal import ABProtocol
internal import ABSystem

/// Turns one request frame into one response. Holds no connection state of its own.
struct Router: Sendable {
    struct Reply {
        var response: RPCResponse
        var shutdownAfterwards = false
    }

    let configuration: DaemonConfiguration
    let sessions: SessionManager
    let shutdown: ShutdownRequest

    func respond(to frame: [UInt8], greeted: inout Bool) async -> Reply {
        let request: RPCRequest
        do {
            request = try RPCCodec.decodeRequest(frame)
        } catch {
            return Reply(response: RPCResponse(id: nil, error: error))
        }
        do {
            return try await dispatch(request, greeted: &greeted)
        } catch {
            return Reply(response: RPCResponse(id: request.id, error: error))
        }
    }

    private func dispatch(_ request: RPCRequest, greeted: inout Bool) async throws(ABError) -> Reply {
        guard let method = RPCMethod(rawValue: request.method) else {
            throw ABError(.invalidArguments, "unknown method \(request.method)")
        }
        guard greeted || method == .hello else {
            throw ABError(.protocolMismatch, "the first request on a connection must be hello")
        }
        try CommandCatalog.validate(request.params, for: method)
        switch method {
        case .hello:
            let params = try decode(HelloParams.self, from: request)
            guard params.protocolVersion == ProtocolVersion.current else {
                throw ABError(
                    .protocolMismatch,
                    "client speaks protocol \(params.protocolVersion), daemon speaks \(ProtocolVersion.current)",
                    hint: "run `agent-browser daemon stop` and retry")
            }
            greeted = true
            return try reply(
                request,
                HelloResult(
                    protocolVersion: ProtocolVersion.current,
                    daemonBuild: configuration.buildID,
                    pid: CurrentProcess.pid,
                    sessionCount: await sessions.list().count))

        case .daemonStatus:
            return try reply(
                request,
                DaemonStatusResult(
                    pid: CurrentProcess.pid,
                    daemonBuild: configuration.buildID,
                    protocolVersion: ProtocolVersion.current,
                    sessions: await sessions.list()))

        case .daemonStop:
            var result = try reply(request, Acknowledgement())
            result.shutdownAfterwards = true
            return result

        case .sessionOpen:
            let params = try decode(SessionOpenParams.self, from: request)
            return try reply(request, try await sessions.open(params.session, profile: params.profile))

        case .sessionList:
            return try reply(request, SessionListResult(sessions: await sessions.list()))

        case .sessionClose:
            let params = try decode(SessionParams.self, from: request)
            try await sessions.close(params.session)
            return try reply(request, Acknowledgement())

        case .pageOpen:
            let params = try decode(PageOpenParams.self, from: request)
            let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(30)
            let outcome = try await sessions.withPage(of: params.session, autoOpen: true, timeout: timeout) { browser, _ async throws(ABError) in
                let page = try await browser.tabs.page(for: params.tab)
                return try await page.open(params.url, timeout: timeout)
            }
            return try reply(request, Self.navigationResult(outcome))

        case .pageSnapshot:
            let params = try decode(PageSnapshotParams.self, from: request)
            let mode = params.mode ?? .interactive
            let snapshot = try await sessions.withPage(of: params.session, timeout: .seconds(15)) { browser, _ async throws(ABError) in
                let page = try await browser.tabs.page(for: params.tab)
                return try await page.snapshot(mode: mode)
            }
            return try reply(request, snapshot)

        case .pageClick:
            let params = try decode(PageClickParams.self, from: request)
            try Self.validateGeneration(params.expectedGeneration)
            let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(10)
            let outcome = try await sessions.withPage(of: params.session, timeout: timeout) { browser, _ async throws(ABError) in
                try await browser.tabs.performAction(on: params.tab, timeout: timeout) { page async throws(ABError) in
                    try await page.click(
                        target: params.target,
                        button: params.button ?? .left,
                        doubleClick: params.doubleClick ?? false,
                        expectedGeneration: params.expectedGeneration,
                        includeSnapshot: params.includeSnapshot ?? false,
                        timeout: timeout
                    )
                }
            }
            return try reply(request, Self.actionResult(outcome))

        case .pageFill:
            let params = try decode(PageFillParams.self, from: request)
            try Self.validateGeneration(params.expectedGeneration)
            let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(10)
            let outcome = try await sessions.withPage(of: params.session, timeout: timeout) { browser, _ async throws(ABError) in
                try await browser.tabs.performAction(on: params.tab, timeout: timeout) { page async throws(ABError) in
                    try await page.fill(
                        target: params.target,
                        value: params.value,
                        expectedGeneration: params.expectedGeneration,
                        includeSnapshot: params.includeSnapshot ?? false,
                        timeout: timeout
                    )
                }
            }
            return try reply(request, Self.actionResult(outcome))

        case .pageType:
            let params = try decode(PageTypeParams.self, from: request)
            try Self.validateGeneration(params.expectedGeneration)
            let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(10)
            let outcome = try await sessions.withPage(of: params.session, timeout: timeout) { browser, _ async throws(ABError) in
                try await browser.tabs.performAction(on: params.tab, timeout: timeout) { page async throws(ABError) in
                    try await page.type(
                        target: params.target,
                        text: params.text,
                        expectedGeneration: params.expectedGeneration,
                        includeSnapshot: params.includeSnapshot ?? false,
                        timeout: timeout
                    )
                }
            }
            return try reply(request, Self.actionResult(outcome))

        case .pagePress:
            let params = try decode(PagePressParams.self, from: request)
            let keyPress = try KeyPress(parsing: params.key)
            try Self.validateGeneration(params.expectedGeneration)
            let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(10)
            let outcome = try await sessions.withPage(of: params.session, timeout: timeout) { browser, _ async throws(ABError) in
                try await browser.tabs.performAction(on: params.tab, timeout: timeout) { page async throws(ABError) in
                    try await page.press(
                        key: keyPress,
                        target: params.target,
                        expectedGeneration: params.expectedGeneration,
                        includeSnapshot: params.includeSnapshot ?? false,
                        timeout: timeout
                    )
                }
            }
            return try reply(request, Self.actionResult(outcome))

        case .pageWait:
            let params = try decode(PageWaitParams.self, from: request)
            let spec = try params.waitSpec()
            let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(10)
            let outcome = try await sessions.withPage(of: params.session, timeout: timeout) { browser, _ async throws(ABError) in
                let page = try await browser.tabs.page(for: params.tab)
                return try await page.wait(spec: spec, timeout: timeout)
            }
            return try reply(
                request,
                PageWaitResult(
                    tab: outcome.tab, url: outcome.url, generation: outcome.generation, matched: outcome.matched))

        case .pageEval:
            let params = try decode(PageEvalParams.self, from: request)
            let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(10)
            let outcome = try await sessions.withPage(of: params.session, timeout: timeout) { browser, _ async throws(ABError) in
                let page = try await browser.tabs.page(for: params.tab)
                return try await page.eval(expression: params.expression, timeout: timeout)
            }
            return try reply(
                request,
                PageEvalResult(
                    tab: outcome.tab, url: outcome.url, generation: outcome.generation, value: outcome.value))

        case .pageScreenshot:
            let params = try decode(PageScreenshotParams.self, from: request)
            if let outputPath = params.outputPath {
                guard outputPath.hasPrefix("/") else {
                    throw ABError(.invalidArguments, "outputPath must be an absolute path")
                }
            }
            let timeout = Duration.seconds(15)
            let artifactsDir = configuration.paths.sessionArtifactsDirectory(params.session)
            let outcome = try await sessions.withPage(of: params.session, timeout: timeout) { browser, _ async throws(ABError) in
                let page = try await browser.tabs.page(for: params.tab)
                return try await page.screenshot(
                    outputPath: params.outputPath,
                    fullPage: params.fullPage ?? false,
                    inline: params.inline ?? false,
                    defaultDirectory: artifactsDir,
                    timeout: timeout
                )
            }
            return try reply(
                request,
                PageScreenshotResult(
                    tab: outcome.tab, url: outcome.url, generation: outcome.generation,
                    path: outcome.path, bytes: outcome.bytes, base64: outcome.base64))

        case .pageGet:
            let params = try decode(PageGetParams.self, from: request)
            try params.property.validate(target: params.target, attribute: params.attribute)
            try Self.validateGeneration(params.expectedGeneration)
            let outcome = try await sessions.withPage(of: params.session, timeout: .seconds(10)) { browser, _ async throws(ABError) in
                let page = try await browser.tabs.page(for: params.tab)
                return try await page.get(
                    property: params.property,
                    target: params.target,
                    attribute: params.attribute,
                    expectedGeneration: params.expectedGeneration
                )
            }
            return try reply(
                request,
                PageGetResult(
                    tab: outcome.tab, url: outcome.url, generation: outcome.generation,
                    property: outcome.property, value: outcome.value))

        case .pageBack, .pageForward, .pageReload:
            let params = try decode(PageHistoryParams.self, from: request)
            let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(30)
            let outcome = try await sessions.withPage(of: params.session, timeout: timeout) { browser, _ async throws(ABError) in
                let page = try await browser.tabs.page(for: params.tab)
                switch method {
                case .pageBack: return try await page.back(timeout: timeout)
                case .pageForward: return try await page.forward(timeout: timeout)
                default: return try await page.reload(timeout: timeout)
                }
            }
            return try reply(request, Self.navigationResult(outcome))

        case .tabList:
            let params = try decode(TabListParams.self, from: request)
            let tabs = try await sessions.withPage(of: params.session, timeout: .seconds(10)) { browser, _ async throws(ABError) in
                try await browser.tabs.list()
            }
            return try reply(request, TabListResult(tabs: tabs))

        case .tabNew:
            let params = try decode(TabNewParams.self, from: request)
            let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(30)
            let outcome = try await sessions.withPage(of: params.session, timeout: timeout) { browser, _ async throws(ABError) in
                try await browser.tabs.newTab(url: params.url, timeout: timeout)
            }
            return try reply(
                request, TabNewResult(tab: outcome.tab, navigated: outcome.navigated, generation: outcome.generation))

        case .tabSwitch:
            let params = try decode(TabSwitchParams.self, from: request)
            let tab = try await sessions.withPage(of: params.session, timeout: .seconds(10)) { browser, _ async throws(ABError) in
                try await browser.tabs.switchTab(params.tab)
            }
            return try reply(request, TabSwitchResult(tab: tab))

        case .tabClose:
            let params = try decode(TabCloseParams.self, from: request)
            let outcome = try await sessions.withPage(of: params.session, timeout: .seconds(10)) { browser, _ async throws(ABError) in
                try await browser.tabs.closeTab(params.tab)
            }
            return try reply(request, TabCloseResult(closedTab: outcome.closedTab, activeTab: outcome.activeTab))
        }
    }

    private static func validateTimeout(_ timeoutMs: Int?) throws(ABError) -> Duration? {
        guard let timeoutMs else { return nil }
        guard (1...600_000).contains(timeoutMs) else {
            throw ABError(.invalidArguments, "timeoutMs must be between 1 and 600000")
        }
        return .milliseconds(timeoutMs)
    }

    private static func validateGeneration(_ expectedGeneration: Int?) throws(ABError) {
        guard let expectedGeneration else { return }
        guard expectedGeneration >= 1 else {
            throw ABError(.invalidArguments, "expectedGeneration must be at least 1")
        }
    }

    private static func navigationResult(_ outcome: NavigationOutcome) -> PageNavigationResult {
        PageNavigationResult(
            tab: outcome.tab, url: outcome.url, title: outcome.title,
            generation: outcome.generation, navigated: outcome.navigated)
    }

    private static func actionResult(_ outcome: ActionOutcome) -> ActionResult {
        ActionResult(
            tab: outcome.tab, url: outcome.url, generation: outcome.generation,
            navigated: outcome.navigated, domChanged: outcome.domChanged, snapshot: outcome.snapshot,
            openedTab: outcome.openedTab)
    }

    private func decode<T: Decodable>(_ type: T.Type, from request: RPCRequest) throws(ABError) -> T {
        guard let params = request.params else {
            throw ABError(.invalidArguments, "\(request.method) requires params")
        }
        do {
            return try params.decode(type)
        } catch let error as ABError {
            throw error
        } catch {
            throw ABError(.invalidArguments, "invalid params for \(request.method)")
        }
    }

    private func reply(_ request: RPCRequest, _ result: some Encodable) throws(ABError) -> Reply {
        do {
            return Reply(response: RPCResponse(id: request.id, result: try JSONValue(encoding: result)))
        } catch {
            throw ABError(.internalError, "cannot encode the result of \(request.method)")
        }
    }
}
