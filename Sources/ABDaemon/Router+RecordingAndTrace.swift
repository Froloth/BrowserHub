internal import ABChromium
internal import ABCore
internal import ABProtocol

/// Action recording, HAR 1.2 export, and Chromium tracing routes.
extension Router {
    /// Commands a recording keeps: the ones that change what the browser shows and can run again.
    static let recordedMethods: Set<RPCMethod> = [
        .pageOpen, .pageClick, .pageFill, .pageType, .pagePress, .pageBack, .pageForward, .pageReload,
        .tabNew, .tabSwitch, .tabClose, .controlHumanInput
    ]

    func routeDiagnostics(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        switch method {
        case .networkHar:
            return try reply(request, try await networkHar(try decode(NetworkHarParams.self, from: request)))
        case .traceStart:
            let params = try decode(TraceStartParams.self, from: request)
            let started = try await sessions.startTrace(params.session, categories: params.categories ?? [])
            return try reply(request, started)
        case .traceStop:
            let params = try decode(TraceStopParams.self, from: request)
            let path = try await sessions.artifactPath(
                params.path, session: params.session, stem: "trace", extension: "json")
            return try reply(request, try await sessions.stopTrace(params.session, path: path))
        case .recordStart:
            let params = try decode(SessionParams.self, from: request)
            return try reply(request, try await sessions.startRecording(params.session))
        case .recordStop:
            let params = try decode(RecordStopParams.self, from: request)
            let path = try await sessions.artifactPath(
                params.path, session: params.session, stem: "recording", extension: "json")
            return try reply(request, try await sessions.stopRecording(params.session, path: path))
        default:
            let params = try decode(SessionParams.self, from: request)
            return try reply(request, await sessions.recordingStatus(params.session))
        }
    }

    private func networkHar(_ params: NetworkHarParams) async throws(ABError) -> NetworkHarResult {
        let path = try await sessions.artifactPath(
            params.path, session: params.session, stem: "network", extension: "har")
        let show = params.showSensitive ?? false
        let version = configuration.buildID
        return try await withPage(
            of: params.session, tab: params.tab, timeout: .seconds(15)
        ) { page async throws(ABError) in
            let listed = try await page.networkRecords(NetworkFilter(), showSensitive: true)
            let document = HARBuilder.document(listed.records, showSensitive: show, creatorVersion: version)
            let bytes: [UInt8]
            do {
                bytes = try JSONCoding.encode(document) + Array("\n".utf8)
            } catch {
                throw ABError(.internalError, "cannot encode the HAR document")
            }
            try ArtifactFile.writePrivate(bytes, to: path, what: "HAR")
            return NetworkHarResult(
                tab: page.tabID, path: path, entries: listed.records.count, dropped: listed.dropped,
                sensitiveShown: show)
        }
    }

    // MARK: - Recording

    /// Appends the step a successful command made to the session's running recording.
    func recordStep(after method: RPCMethod, request: RPCRequest, reply: Reply) async {
        guard Self.recordedMethods.contains(method), let session = Self.sessionID(of: request),
            let params = request.params, (try? reply.response.get()) != nil,
            await sessions.diagnostics.isRecording(session)
        else { return }
        guard let step = await recordedStep(method, params: params, session: session) else { return }
        await sessions.diagnostics.append(step, to: session)
    }

    private func recordedStep(_ method: RPCMethod, params: JSONValue, session: SessionID) async -> RecordedStep? {
        switch method {
        case .pageFill:
            guard let fill = try? params.decode(PageFillParams.self) else { return nil }
            return await fillStep(fill)
        case .pageType:
            guard let typed = try? params.decode(PageTypeParams.self) else { return nil }
            var step = RecordedStep(method: .pageType, tab: typed.tab)
            step.target = typed.target
            let isSecret = typed.secret == true
            let isProtected = isSecret ? true : await isProtected(typed.target, tab: typed.tab, session: session)
            if isProtected {
                step.redacted = true
            } else {
                step.text = typed.text
            }
            return step
        case .controlHumanInput:
            // What a person typed is never kept: the step only marks that a person acted here.
            var step = RecordedStep(method: .controlHumanInput)
            step.redacted = true
            return step
        default:
            return Self.plainStep(method, params: params)
        }
    }

    private func fillStep(_ fill: PageFillParams) async -> RecordedStep {
        var step = RecordedStep(method: .pageFill, tab: fill.tab)
        step.target = fill.target
        if let name = fill.secretEnv {
            step.secretEnv = name
            step.redacted = true
        } else if fill.secret == true {
            step.redacted = true
        } else if await isProtected(fill.target, tab: fill.tab, session: fill.session) {
            step.redacted = true
        } else {
            step.value = fill.value.expose()
        }
        return step
    }

    /// Steps that never carry typed text.
    private static func plainStep(_ method: RPCMethod, params: JSONValue) -> RecordedStep? {
        switch method {
        case .pageOpen:
            guard let open = try? params.decode(PageOpenParams.self) else { return nil }
            var step = RecordedStep(method: method, tab: open.tab)
            step.url = open.url
            return step
        case .pageClick:
            guard let click = try? params.decode(PageClickParams.self) else { return nil }
            var step = RecordedStep(method: method, tab: click.tab)
            step.target = click.target
            step.button = click.button
            step.doubleClick = click.doubleClick
            return step
        case .pagePress:
            guard let press = try? params.decode(PagePressParams.self) else { return nil }
            var step = RecordedStep(method: method, tab: press.tab)
            step.key = press.key
            step.target = press.target
            return step
        default:
            return tabStep(method, params: params)
        }
    }

    private static func tabStep(_ method: RPCMethod, params: JSONValue) -> RecordedStep? {
        switch method {
        case .tabNew:
            guard let opened = try? params.decode(TabNewParams.self) else { return nil }
            var step = RecordedStep(method: method)
            step.url = opened.url
            return step
        case .tabSwitch:
            guard let switched = try? params.decode(TabSwitchParams.self) else { return nil }
            return RecordedStep(method: method, tab: switched.tab)
        case .tabClose:
            guard let closed = try? params.decode(TabCloseParams.self) else { return nil }
            return RecordedStep(method: method, tab: closed.tab)
        default:
            guard let history = try? params.decode(PageHistoryParams.self) else { return nil }
            return RecordedStep(method: method, tab: history.tab)
        }
    }

    /// Fail-closed: a page that cannot be read counts as protected.
    private func isProtected(_ target: ActionTarget, tab: TabID?, session: SessionID) async -> Bool {
        var unguarded = self
        unguarded.rechecksLease = false
        let checked = try? await unguarded.withPage(of: session, tab: tab, timeout: .seconds(5)) { page in
            await page.isProtectedTarget(target)
        }
        return checked ?? true
    }
}
