internal import ABChromium
internal import ABCore
internal import ABProtocol

/// The pointer and selection commands: hover, select, drag, and scroll.
extension Router {
    func pointerAction(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> ActionOutcome {
        switch method {
        case .pageHover:
            try await pageHover(try decode(PageHoverParams.self, from: request))
        case .pageSelect:
            try await pageSelect(try decode(PageSelectParams.self, from: request))
        case .pageDrag:
            try await pageDrag(try decode(PageDragParams.self, from: request))
        default:
            try await pageScroll(try decode(PageScrollParams.self, from: request))
        }
    }

    private func pageHover(_ params: PageHoverParams) async throws(ABError) -> ActionOutcome {
        try Self.validateGeneration(params.expectedGeneration)
        let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(10)
        return try await performAction(
            session: params.session, tab: params.tab, timeout: timeout
        ) { page async throws(ABError) in
            try await page.hover(
                target: params.target,
                expectedGeneration: params.expectedGeneration,
                includeSnapshot: params.includeSnapshot ?? false,
                timeout: timeout
            )
        }
    }

    private func pageSelect(_ params: PageSelectParams) async throws(ABError) -> ActionOutcome {
        try params.validated()
        try Self.validateGeneration(params.expectedGeneration)
        let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(10)
        return try await performAction(
            session: params.session, tab: params.tab, timeout: timeout
        ) { page async throws(ABError) in
            try await page.select(
                target: params.target,
                values: params.values,
                expectedGeneration: params.expectedGeneration,
                includeSnapshot: params.includeSnapshot ?? false,
                timeout: timeout
            )
        }
    }

    private func pageDrag(_ params: PageDragParams) async throws(ABError) -> ActionOutcome {
        try Self.validateGeneration(params.expectedGeneration)
        let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(10)
        return try await performAction(
            session: params.session, tab: params.tab, timeout: timeout
        ) { page async throws(ABError) in
            try await page.drag(
                source: params.source,
                destination: params.destination,
                expectedGeneration: params.expectedGeneration,
                includeSnapshot: params.includeSnapshot ?? false,
                timeout: timeout
            )
        }
    }

    private func pageScroll(_ params: PageScrollParams) async throws(ABError) -> ActionOutcome {
        let scroll = try params.scrollRequest()
        try Self.validateGeneration(params.expectedGeneration)
        let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(10)
        return try await performAction(
            session: params.session, tab: params.tab, timeout: timeout
        ) { page async throws(ABError) in
            try await page.scroll(
                scroll,
                expectedGeneration: params.expectedGeneration,
                includeSnapshot: params.includeSnapshot ?? false,
                timeout: timeout
            )
        }
    }
}
