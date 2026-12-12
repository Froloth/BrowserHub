internal import ABChromium
internal import ABCore
internal import ABProtocol

/// Cookie and Web Storage commands, and the dispatch of every browser-state command.
extension Router {
    func routeBrowserState(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        switch method {
        case .dialogStatus, .dialogAccept, .dialogDismiss:
            return try await routeDialog(method, request)
        case .cookieList, .cookieSet, .cookieDelete, .cookieClear:
            return try await routeCookie(method, request)
        case .storageList, .storageGet, .storageSet, .storageDelete, .storageClear:
            return try reply(request, try await webStorage(method, try decode(StorageParams.self, from: request)))
        default:
            return try await routeTransfer(method, request)
        }
    }

    private func routeCookie(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        switch method {
        case .cookieList:
            let params = try decode(CookieListParams.self, from: request)
            let showValues = params.showValues ?? false
            let cookies = try await withPage(
                of: params.session, tab: params.tab, timeout: .seconds(10)
            ) { page async throws(ABError) in
                try await page.cookies()
            }
            let selected = cookies.filter { cookie in params.domain.map(cookie.belongs(toDomain:)) ?? true }
            let shown = showValues ? selected : selected.map { $0.masked() }
            return try reply(request, CookieListResult(cookies: shown, valuesShown: showValues))
        case .cookieSet:
            return try reply(request, try await setCookie(try decode(CookieSetParams.self, from: request)))
        case .cookieDelete:
            let params = try decode(CookieDeleteParams.self, from: request)
            try CookieRecord.validate(name: params.name, value: "")
            try Self.validateCookieURL(params.url)
            try await withPage(
                of: params.session, tab: params.tab, timeout: .seconds(10)
            ) { page async throws(ABError) in
                try await page.deleteCookies(
                    name: params.name, url: params.url, domain: params.domain, path: params.path)
            }
            return try reply(request, CookieChangeResult(action: "deleted", name: params.name))
        default:
            let params = try decode(PageTabParams.self, from: request)
            try await withPage(
                of: params.session, tab: params.tab, timeout: .seconds(10)
            ) { page async throws(ABError) in
                try await page.clearCookies()
            }
            return try reply(request, CookieChangeResult(action: "cleared"))
        }
    }

    private func setCookie(_ params: CookieSetParams) async throws(ABError) -> CookieChangeResult {
        try CookieRecord.validate(name: params.name, value: params.value.expose())
        try Self.validateCookieURL(params.url)
        var spec = CookieSpec(name: params.name, value: params.value)
        spec.url = params.url
        spec.domain = params.domain
        spec.path = params.path
        spec.secure = params.secure ?? false
        spec.httpOnly = params.httpOnly ?? false
        spec.sameSite = params.sameSite
        let cookie = spec
        try await withPage(of: params.session, tab: params.tab, timeout: .seconds(10)) { page async throws(ABError) in
            try await page.setCookie(cookie)
        }
        return CookieChangeResult(action: "set", name: params.name)
    }

    private static func validateCookieURL(_ url: String?) throws(ABError) {
        guard let url else { return }
        let parsed = try PageURL(parsing: url)
        guard parsed.rawValue != "about:blank" else {
            throw ABError(.invalidArguments, "a cookie URL must be http or https")
        }
    }

    private func webStorage(_ method: RPCMethod, _ params: StorageParams) async throws(ABError) -> StorageResult {
        let operation = try Self.storageOperation(method, params)
        let scope = params.scope
        let outcome = try await withPage(
            of: params.session, tab: params.tab, timeout: .seconds(10)
        ) { page async throws(ABError) in
            try await page.webStorage(operation, scope: scope)
        }
        return StorageResult(
            tab: outcome.tab, scope: scope, origin: outcome.origin, entries: outcome.entries, key: params.key,
            value: outcome.value, removed: outcome.removed)
    }

    private static func storageOperation(
        _ method: RPCMethod,
        _ params: StorageParams
    ) throws(ABError) -> StorageOperation {
        switch method {
        case .storageList: return .list
        case .storageClear: return .clear
        default: break
        }
        guard let key = params.key else {
            throw ABError(.invalidArguments, "\(method.rawValue) requires the parameter key")
        }
        switch method {
        case .storageGet: return .get(key: key)
        case .storageDelete: return .delete(key: key)
        default:
            guard let value = params.value else {
                throw ABError(.invalidArguments, "\(method.rawValue) requires the parameter value")
            }
            return .set(key: key, value: value)
        }
    }
}
