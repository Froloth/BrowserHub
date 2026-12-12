public import ABCore

/// What `session relaunch` carries from a browser to the one that replaces it: every cookie of the
/// default context, session cookies included, and the open tabs with the active one.
public struct BrowserCarryOver: Sendable {
    /// Fields of a `Storage.getCookies` cookie that `Storage.setCookies` takes back as a `CookieParam`.
    static let cookieFields = [
        "name", "value", "domain", "path", "secure", "httpOnly", "sameSite", "priority", "sourceScheme",
        "sourcePort", "partitionKey"
    ]

    /// One `CookieParam` per cookie.
    var cookies: [JSONValue]
    public var plan: RestorePlan

    public var cookieCount: Int { cookies.count }

    public static func capture(from browser: ChromiumBrowser) async throws(ABError) -> Self {
        let tabs = browser.tabs
        let result = try await tabs.send("Storage.getCookies", deadline: ContinuousClock.now + .seconds(10))
        let params = (result["cookies"]?.arrayValue ?? []).compactMap(cookieParam)
        let open = try await tabs.list()
        let active = open.firstIndex(where: \.active) ?? 0
        return Self(cookies: params, plan: RestorePlan(urls: open.map(\.url), activeIndex: active))
    }

    /// Sets the carried cookies in `browser`. Returns how many there were.
    public func restoreCookies(into browser: ChromiumBrowser) async throws(ABError) -> Int {
        guard !cookies.isEmpty else { return 0 }
        _ = try await browser.tabs.send(
            "Storage.setCookies", params: ["cookies": .array(cookies)], deadline: ContinuousClock.now + .seconds(10))
        return cookies.count
    }

    /// A session cookie has no `expires`, so it stays a session cookie in the new browser.
    static func cookieParam(_ cookie: JSONValue) -> JSONValue? {
        guard case .object(let fields) = cookie, fields["name"]?.stringValue != nil,
            fields["domain"]?.stringValue != nil
        else { return nil }
        var param: [String: JSONValue] = [:]
        for key in cookieFields {
            param[key] = fields[key]
        }
        if fields["session"]?.boolValue != true {
            param["expires"] = fields["expires"]
        }
        return .object(param)
    }
}
