/// The `SameSite` attribute of a cookie.
public enum SameSitePolicy: String, Sendable, Codable, CaseIterable {
    case strict = "Strict"
    case lax = "Lax"
    /// `SameSite=None`: sent on cross-site requests too (needs `Secure`).
    case noRestriction = "None"

    /// Accepts the attribute in any letter case.
    public init(parsing text: String) throws(ABError) {
        guard let policy = Self.allCases.first(where: { $0.rawValue.lowercased() == text.lowercased() }) else {
            throw ABError(.invalidArguments, "invalid SameSite value", hint: "use Strict, Lax, or None")
        }
        self = policy
    }
}

/// A browser cookie. `value` is masked as `[REDACTED]` unless the caller asks for values.
public struct CookieRecord: Sendable, Equatable, Codable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    /// Expiry in seconds since 1970, or nil for a session cookie.
    public var expires: Double?
    public var httpOnly: Bool
    public var secure: Bool
    public var sameSite: SameSitePolicy?

    public init(
        name: String,
        value: String,
        domain: String,
        path: String,
        expires: Double? = nil,
        httpOnly: Bool = false,
        secure: Bool = false,
        sameSite: SameSitePolicy? = nil
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expires = expires
        self.httpOnly = httpOnly
        self.secure = secure
        self.sameSite = sameSite
    }

    /// The same cookie with its value replaced by `[REDACTED]`.
    public func masked() -> Self {
        var copy = self
        copy.value = Redacted<String>.placeholder
        return copy
    }

    /// True when the cookie belongs to `host` or one of its subdomains (case-insensitive, leading dot ignored).
    public func belongs(toDomain host: String) -> Bool {
        let own = domain.lowercased().drop { $0 == "." }
        let wanted = host.lowercased().drop { $0 == "." }
        return own == wanted || own.hasSuffix("." + wanted)
    }

    /// Rejects names and values a `Set-Cookie` header cannot carry.
    public static func validate(name: String, value: String) throws(ABError) {
        let separators = "=;, \t\"()<>@:\\/[]?{}"
        guard !name.isEmpty, !name.contains(where: { separators.contains($0) || isControl($0) }) else {
            throw ABError(.invalidArguments, "invalid cookie name", hint: "use a token without spaces or separators")
        }
        guard !value.contains(where: { $0 == ";" || isControl($0) }) else {
            throw ABError(.invalidArguments, "a cookie value must not contain ; or control characters")
        }
    }

    private static func isControl(_ character: Character) -> Bool {
        character.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}

/// Which Web Storage area a command reads or writes.
public enum StorageScope: String, Sendable, Codable, CaseIterable {
    /// `window.localStorage`.
    case local
    /// `window.sessionStorage`.
    case session
}

/// One key and value of a Web Storage area.
public struct StorageEntry: Sendable, Equatable, Codable {
    public var key: String
    public var value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

/// The state of a download as the browser reports it.
public enum DownloadState: String, Sendable, Codable {
    case inProgress
    case completed
    case canceled
}

/// A download the browser started in a session.
public struct DownloadRecord: Sendable, Equatable, Codable {
    /// The browser's identifier of the download.
    public var id: String
    public var url: String
    public var suggestedFilename: String
    public var state: DownloadState
    public var receivedBytes: Int
    /// Total size, or nil when the server did not say.
    public var totalBytes: Int?
    /// Where the file is; set once the download completed.
    public var path: String?
    /// The tab that started the download, when known.
    public var tab: TabID?

    public init(
        id: String,
        url: String,
        suggestedFilename: String,
        state: DownloadState = .inProgress,
        receivedBytes: Int = 0,
        totalBytes: Int? = nil,
        path: String? = nil,
        tab: TabID? = nil
    ) {
        self.id = id
        self.url = url
        self.suggestedFilename = suggestedFilename
        self.state = state
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
        self.path = path
        self.tab = tab
    }

    /// A file name safe to join to the downloads directory: no path separators, no NUL, never `.` or `..`.
    public static func safeFilename(_ suggested: String) -> String {
        let cleaned = String(suggested.map { $0 == "/" || $0 == "\\" || $0 == "\u{0}" ? "_" : $0 })
        guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else { return "download" }
        return cleaned
    }
}

/// A PDF printed from a tab.
public struct PDFResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    /// The file the PDF was written to.
    public var path: String
    public var bytes: Int
    /// The PDF bytes in base64, only when inline output was asked for.
    public var base64: String?

    public init(tab: String, url: String, path: String, bytes: Int, base64: String? = nil) {
        self.tab = tab
        self.url = url
        self.path = path
        self.bytes = bytes
        self.base64 = base64
    }
}
