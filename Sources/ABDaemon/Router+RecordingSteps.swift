internal import ABChromium
internal import ABCore
internal import ABProtocol

/// What a recording needs to know about the targets of a command. It is read before the command runs:
/// afterwards the page may be another one, and a ref or a selector may name nothing or something else.
struct RecordingCapture: Sendable, Equatable {
    /// False only when the target of a `fill` or `type` is certainly not a password field. Nil for a
    /// command that types nothing.
    var isProtected: Bool?
    /// Selectors for a target that is an `@eN` ref.
    var fallbackTargets: [ActionTarget] = []
    var destinationFallbacks: [ActionTarget] = []
}

/// The steps of an action recording.
extension Router {
    /// Reads what the recording needs from the page, when the session records and the command is one a
    /// recording keeps. Nil otherwise.
    func captureForRecording(before method: RPCMethod, request: RPCRequest) async -> RecordingCapture? {
        guard Self.recordedMethods.contains(method), method != .controlHumanInput,
            let session = Self.sessionID(of: request), let params = request.params,
            await sessions.diagnostics.isRecording(session)
        else { return nil }
        let target = Self.target(params["target"] ?? params["source"])
        let destination = Self.target(params["destination"])
        let typesText = method == .pageFill || method == .pageType
        guard let target, typesText || Self.isRef(target) || Self.isRef(destination) else {
            return RecordingCapture()
        }
        let tab = params["tab"]?.stringValue.flatMap { try? TabID(parsing: $0) }
        var unguarded = self
        unguarded.rechecksLease = false
        let read = try? await unguarded.withPage(of: session, tab: tab, timeout: .seconds(5)) { page in
            var capture = RecordingCapture(fallbackTargets: await page.semanticFallbacks(for: target))
            if typesText {
                capture.isProtected = await page.isProtectedTarget(target)
            }
            if let destination {
                capture.destinationFallbacks = await page.semanticFallbacks(for: destination)
            }
            return capture
        }
        // Fail-closed: a page that cannot be read counts as protected.
        return read ?? RecordingCapture(isProtected: typesText ? true : nil)
    }

    private static func target(_ value: JSONValue?) -> ActionTarget? {
        value?.stringValue.flatMap { try? ActionTarget(parsing: $0) }
    }

    private static func isRef(_ target: ActionTarget?) -> Bool {
        if case .elementRef = target { return true }
        return false
    }

    /// Appends the step a successful command made to the session's running recording.
    func recordStep(after method: RPCMethod, request: RPCRequest, reply: Reply, capture: RecordingCapture?) async {
        guard Self.recordedMethods.contains(method), let session = Self.sessionID(of: request),
            let params = request.params, (try? reply.response.get()) != nil,
            await sessions.diagnostics.isRecording(session)
        else { return }
        guard let step = Self.recordedStep(method, params: params, capture: capture) else { return }
        await sessions.diagnostics.append(step, to: session)
    }

    /// The step of a command. Without a capture, typed text counts as protected and is withheld.
    static func recordedStep(_ method: RPCMethod, params: JSONValue, capture: RecordingCapture?) -> RecordedStep? {
        let isProtected = capture?.isProtected ?? true
        let recorded: RecordedStep?
        switch method {
        case .pageFill:
            recorded = (try? params.decode(PageFillParams.self)).map { fillStep($0, isProtected: isProtected) }
        case .pageType:
            recorded = (try? params.decode(PageTypeParams.self)).map { typeStep($0, isProtected: isProtected) }
        case .controlHumanInput:
            // What a person typed is never kept: the step only marks that a person acted here.
            var marker = RecordedStep(method: .controlHumanInput)
            marker.redacted = true
            return marker
        case .pageHover, .pageSelect, .pageDrag, .pageScroll:
            recorded = pointerStep(method, params: params)
        default:
            recorded = plainStep(method, params: params)
        }
        guard var step = recorded else { return nil }
        if isRef(step.target), let fallbacks = capture?.fallbackTargets, !fallbacks.isEmpty {
            step.fallbackTargets = fallbacks
        }
        if isRef(step.destination), let fallbacks = capture?.destinationFallbacks, !fallbacks.isEmpty {
            step.destinationFallbacks = fallbacks
        }
        return step
    }

    private static func fillStep(_ fill: PageFillParams, isProtected: Bool) -> RecordedStep {
        var step = RecordedStep(method: .pageFill, tab: fill.tab)
        step.target = fill.target
        if let name = fill.secretEnv {
            step.secretEnv = name
            step.redacted = true
        } else if fill.secret == true || isProtected {
            step.redacted = true
        } else {
            step.value = fill.value.expose()
        }
        return step
    }

    private static func typeStep(_ typed: PageTypeParams, isProtected: Bool) -> RecordedStep {
        var step = RecordedStep(method: .pageType, tab: typed.tab)
        step.target = typed.target
        if typed.secret == true || isProtected {
            step.redacted = true
        } else {
            step.text = typed.text
        }
        return step
    }

    /// Hover, select, drag and scroll steps.
    private static func pointerStep(_ method: RPCMethod, params: JSONValue) -> RecordedStep? {
        switch method {
        case .pageHover:
            guard let hover = try? params.decode(PageHoverParams.self) else { return nil }
            var step = RecordedStep(method: method, tab: hover.tab)
            step.target = hover.target
            return step
        case .pageSelect:
            guard let select = try? params.decode(PageSelectParams.self) else { return nil }
            var step = RecordedStep(method: method, tab: select.tab)
            step.target = select.target
            step.values = select.values
            return step
        case .pageDrag:
            guard let drag = try? params.decode(PageDragParams.self) else { return nil }
            var step = RecordedStep(method: method, tab: drag.tab)
            step.target = drag.source
            step.destination = drag.destination
            return step
        default:
            guard let scroll = try? params.decode(PageScrollParams.self) else { return nil }
            var step = RecordedStep(method: method, tab: scroll.tab)
            step.target = scroll.target
            step.x = scroll.x
            step.y = scroll.y
            step.deltaX = scroll.deltaX
            step.deltaY = scroll.deltaY
            return step
        }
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
}
