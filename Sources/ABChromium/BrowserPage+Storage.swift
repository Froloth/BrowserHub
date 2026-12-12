public import ABCore

/// A cookie to set. Without `url` and `domain` it is set for the tab's URL.
public struct CookieSpec: Sendable, Equatable {
    public var name: String
    public var value: Redacted<String>
    public var url: String?
    public var domain: String?
    public var path: String?
    public var secure = false
    public var httpOnly = false
    public var sameSite: SameSitePolicy?

    public init(name: String, value: Redacted<String>) {
        self.name = name
        self.value = value
    }
}

/// What a Web Storage command does.
public enum StorageOperation: Sendable, Equatable {
    case list
    case get(key: String)
    case set(key: String, value: Redacted<String>)
    case delete(key: String)
    case clear
}

/// The result of a Web Storage command on the tab's main frame.
public struct WebStorageOutcome: Sendable, Equatable {
    public var tab: String
    public var origin: String
    public var entries: [StorageEntry]?
    public var value: String?
    public var removed: Int?
}

/// Cookies (`Storage.getCookies`, `Network.setCookie`, `Network.deleteCookies`, `Network.clearBrowserCookies`)
/// and Web Storage through one parameterized function in the automated Chrome engine's isolated world.
extension BrowserPage {
    private static let webStorageScript = """
        function(scope, op, key, value) {
          try {
            const origin = location.origin;
            if (origin === 'null' || location.protocol === 'about:' || location.protocol === 'data:') {
              return { error: 'opaque' };
            }
            const store = scope === 'session' ? window.sessionStorage : window.localStorage;
            if (op === 'list') {
              const entries = [];
              for (let i = 0; i < store.length; i++) {
                const k = store.key(i);
                entries.push({ key: k, value: store.getItem(k) });
              }
              return { origin, entries };
            }
            if (op === 'get') {
              const found = store.getItem(key);
              return found === null ? { origin, missing: true } : { origin, value: found };
            }
            if (op === 'set') { store.setItem(key, value); return { origin }; }
            if (op === 'delete') {
              const had = store.getItem(key) !== null;
              store.removeItem(key);
              return { origin, removed: had ? 1 : 0 };
            }
            const count = store.length;
            store.clear();
            return { origin, removed: count };
          } catch (e) {
            return { error: String((e && e.message) || e) };
          }
        }
        """

    // MARK: - Cookies

    /// Every cookie of the browser's default context.
    public func cookies() async throws(ABError) -> [CookieRecord] {
        try await ensureAttached()
        let result = try await send("Storage.getCookies")
        return (result["cookies"]?.arrayValue ?? []).compactMap(Self.cookieRecord)
    }

    public func setCookie(_ spec: CookieSpec) async throws(ABError) {
        try await ensureAttached()
        var params: [String: JSONValue] = [
            "name": .string(spec.name),
            "value": .string(spec.value.expose()),
            "secure": .bool(spec.secure),
            "httpOnly": .bool(spec.httpOnly)
        ]
        try addCookieScope(url: spec.url, domain: spec.domain, path: spec.path, to: &params)
        if let sameSite = spec.sameSite {
            params["sameSite"] = .string(sameSite.rawValue)
        }
        let result = try await send("Network.setCookie", params: .object(params), sessionID: mainSessionID)
        guard result["success"]?.boolValue != false else {
            throw ABError(
                .actionFailed, "the browser rejected the cookie \(spec.name)",
                hint: "SameSite=None needs --secure, and a secure cookie needs an https URL")
        }
    }

    public func deleteCookies(
        name: String,
        url: String?,
        domain: String?,
        path: String?
    ) async throws(ABError) {
        try await ensureAttached()
        var params: [String: JSONValue] = ["name": .string(name)]
        try addCookieScope(url: url, domain: domain, path: path, to: &params)
        _ = try await send("Network.deleteCookies", params: .object(params), sessionID: mainSessionID)
    }

    public func clearCookies() async throws(ABError) {
        try await ensureAttached()
        _ = try await send("Network.clearBrowserCookies", sessionID: mainSessionID)
    }

    private func addCookieScope(
        url: String?,
        domain: String?,
        path: String?,
        to params: inout [String: JSONValue]
    ) throws(ABError) {
        if let domain {
            params["domain"] = .string(domain)
        }
        if let url {
            params["url"] = .string(url)
        } else if domain == nil {
            guard currentURL.hasPrefix("http://") || currentURL.hasPrefix("https://") else {
                throw ABError(
                    .invalidArguments, "the tab has no http or https URL to scope the cookie to",
                    hint: "pass --url or --domain")
            }
            params["url"] = .string(currentURL)
        }
        if let path {
            params["path"] = .string(path)
        }
    }

    private static func cookieRecord(_ value: JSONValue) -> CookieRecord? {
        guard let name = value["name"]?.stringValue, let domain = value["domain"]?.stringValue else { return nil }
        let isSession = value["session"]?.boolValue ?? false
        var expires: Double?
        if case .number(let seconds) = value["expires"] {
            expires = seconds
        }
        return CookieRecord(
            name: name,
            value: value["value"]?.stringValue ?? "",
            domain: domain,
            path: value["path"]?.stringValue ?? "/",
            expires: isSession || (expires ?? -1) < 0 ? nil : expires,
            httpOnly: value["httpOnly"]?.boolValue ?? false,
            secure: value["secure"]?.boolValue ?? false,
            sameSite: value["sameSite"]?.stringValue.flatMap { try? SameSitePolicy(parsing: $0) })
    }

    // MARK: - Web Storage

    /// Runs a Web Storage command on the main frame's origin. `about:blank` and other opaque origins fail
    /// with `action_failed`; a missing key on `get` fails with `target_not_found`.
    public func webStorage(
        _ operation: StorageOperation,
        scope: StorageScope
    ) async throws(ABError) -> WebStorageOutcome {
        try await ensureAttached()
        let contextID = try await isolatedContextID(frameID: mainFrameID, sessionID: mainSessionID)
        let arguments = Self.arguments(of: operation)
        let response = try await send(
            "Runtime.callFunctionOn",
            params: [
                "functionDeclaration": .string(Self.webStorageScript),
                "executionContextId": .number(Double(contextID)),
                "arguments": .array(([.string(scope.rawValue)] + arguments).map { ["value": $0] }),
                "returnByValue": true
            ],
            sessionID: mainSessionID)
        let result = response["result"]?["value"] ?? .null
        try Self.checkStorageResult(result, key: arguments[1].stringValue, url: currentURL)
        let entries = result["entries"]?.arrayValue?.compactMap { entry -> StorageEntry? in
            guard let entryKey = entry["key"]?.stringValue else { return nil }
            return StorageEntry(key: entryKey, value: entry["value"]?.stringValue ?? "")
        }
        return WebStorageOutcome(
            tab: tabID.rawValue, origin: result["origin"]?.stringValue ?? "", entries: entries,
            value: result["value"]?.stringValue, removed: result["removed"]?.intValue)
    }

    /// The operation name, key, and value passed to the storage function.
    private static func arguments(of operation: StorageOperation) -> [JSONValue] {
        switch operation {
        case .list: ["list", .null, .null]
        case .get(let key): ["get", .string(key), .null]
        case let .set(key, value): ["set", .string(key), .string(value.expose())]
        case .delete(let key): ["delete", .string(key), .null]
        case .clear: ["clear", .null, .null]
        }
    }

    private static func checkStorageResult(_ result: JSONValue, key: String?, url: String) throws(ABError) {
        if let error = result["error"]?.stringValue {
            guard error == "opaque" else {
                throw ABError(.actionFailed, "Web Storage failed: \(error.prefix(200))")
            }
            throw ABError(
                .actionFailed, "the page at \(url.prefix(128)) has no storage origin",
                hint: "open an http or https page first")
        }
        if result["missing"]?.boolValue == true {
            throw ABError(
                .targetNotFound, "no storage key \(key?.prefix(128) ?? "")",
                hint: "run `browserctl storage list`")
        }
    }
}
