public import ABCore

/// Params of commands that act on one tab and take nothing else (`cookie.clear`, `download.list`).
public struct PageTabParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?

    public init(session: SessionID, tab: TabID? = nil) {
        self.session = session
        self.tab = tab
    }
}

public struct CookieListParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    /// Keep only cookies of this host and its subdomains.
    public var domain: String?
    /// Return cookie values. Without it every value is `[REDACTED]`.
    public var showValues: Bool?

    public init(session: SessionID, tab: TabID? = nil, domain: String? = nil, showValues: Bool? = nil) {
        self.session = session
        self.tab = tab
        self.domain = domain
        self.showValues = showValues
    }
}

public struct CookieListResult: Sendable, Equatable, Codable {
    public var cookies: [CookieRecord]
    /// False when every value was replaced by `[REDACTED]`.
    public var valuesShown: Bool

    public init(cookies: [CookieRecord], valuesShown: Bool) {
        self.cookies = cookies
        self.valuesShown = valuesShown
    }
}

public struct CookieSetParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var name: String
    public var value: Redacted<String>
    /// The URL the cookie is for. Without it and without `domain`, the tab's URL.
    public var url: String?
    public var domain: String?
    public var path: String?
    public var secure: Bool?
    public var httpOnly: Bool?
    public var sameSite: SameSitePolicy?

    public init(session: SessionID, tab: TabID? = nil, name: String, value: Redacted<String>) {
        self.session = session
        self.tab = tab
        self.name = name
        self.value = value
    }
}

public struct CookieDeleteParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var name: String
    public var url: String?
    public var domain: String?
    public var path: String?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        name: String,
        url: String? = nil,
        domain: String? = nil,
        path: String? = nil
    ) {
        self.session = session
        self.tab = tab
        self.name = name
        self.url = url
        self.domain = domain
        self.path = path
    }
}

/// The result of `cookie.set`, `cookie.delete`, and `cookie.clear`.
public struct CookieChangeResult: Sendable, Equatable, Codable {
    /// `set`, `deleted`, or `cleared`.
    public var action: String
    public var name: String?

    public init(action: String, name: String? = nil) {
        self.action = action
        self.name = name
    }
}

/// Params of every `storage.*` command. Which keys a command needs is in its catalog descriptor.
public struct StorageParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    /// Use `sessionStorage` instead of `localStorage`.
    public var sessionStorage: Bool?
    public var key: String?
    public var value: Redacted<String>?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        sessionStorage: Bool? = nil,
        key: String? = nil,
        value: Redacted<String>? = nil
    ) {
        self.session = session
        self.tab = tab
        self.sessionStorage = sessionStorage
        self.key = key
        self.value = value
    }

    public var scope: StorageScope { sessionStorage == true ? .session : .local }
}

/// The result of every `storage.*` command.
public struct StorageResult: Sendable, Equatable, Codable {
    public var tab: String
    public var scope: StorageScope
    /// The origin whose storage was used.
    public var origin: String
    /// Every entry, for `storage.list`.
    public var entries: [StorageEntry]?
    public var key: String?
    /// The value of `key`, for `storage.get`.
    public var value: String?
    /// Entries removed by `storage.delete` or `storage.clear`.
    public var removed: Int?

    public init(
        tab: String,
        scope: StorageScope,
        origin: String,
        entries: [StorageEntry]? = nil,
        key: String? = nil,
        value: String? = nil,
        removed: Int? = nil
    ) {
        self.tab = tab
        self.scope = scope
        self.origin = origin
        self.entries = entries
        self.key = key
        self.value = value
        self.removed = removed
    }
}
