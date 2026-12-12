internal import ABChromium
internal import ABCore
internal import ABProtocol

/// Action recording, HAR 1.2 export, and Chromium tracing routes.
extension Router {
    /// Commands a recording keeps: the ones that change what the browser shows and can run again.
    static let recordedMethods: Set<RPCMethod> = [
        .pageOpen, .pageClick, .pageFill, .pageType, .pagePress, .pageBack, .pageForward, .pageReload,
        .tabNew, .tabSwitch, .tabClose, .controlHumanInput, .pageHover, .pageSelect, .pageDrag, .pageScroll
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
}
