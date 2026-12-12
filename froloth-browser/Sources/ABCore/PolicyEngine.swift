internal import Foundation

/// A host rule of a session policy: an exact host (`example.com`) or every subdomain of a host
/// (`*.example.com`, which does not match `example.com` itself). Matching ignores case, scheme, and port.
public struct DomainPattern: Sendable, Hashable, CustomStringConvertible {
    /// The host without the `*.` prefix, in lower case.
    public let host: String
    public let matchesSubdomains: Bool

    public init(parsing text: String) throws(ABError) {
        var body = text.lowercased()
        let wildcard = body.hasPrefix("*.")
        if wildcard {
            body.removeFirst(2)
        }
        if body.hasSuffix(".") {
            body.removeLast()
        }
        guard Self.isValidHost(body) else {
            throw ABError(
                .invalidArguments, "invalid domain pattern \(String(text.prefix(128)))",
                hint: "give a host such as example.com or *.example.com, without scheme, port, or path",
                details: ["pattern": .string(String(text.prefix(128)))])
        }
        self.host = body
        self.matchesSubdomains = wildcard
    }

    public var description: String { matchesSubdomains ? "*." + host : host }

    /// True when `candidate` (a lower-case host without a trailing dot) is covered by this pattern.
    public func matches(host candidate: String) -> Bool {
        matchesSubdomains ? candidate.hasSuffix("." + host) : candidate == host
    }

    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            return host.dropFirst().dropLast().allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." }
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.unicodeScalars.allSatisfy { scalar in
                    scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar)
                        || scalar == "-" || scalar == "_")
                }
        }
    }
}

/// The rules a session is opened with. Pure configuration; `PolicyEngine` validates and applies it.
public struct PolicyConfig: Sendable, Equatable, Codable {
    public static let allowDomainsEnvironmentKey = "FROLOTH_BROWSER_ALLOW_DOMAINS"
    public static let denyDomainsEnvironmentKey = "FROLOTH_BROWSER_DENY_DOMAINS"
    public static let noEvalEnvironmentKey = "FROLOTH_BROWSER_NO_EVAL"

    /// When not empty, only these hosts may be opened.
    public var allowDomains: [String]
    /// Hosts that may never be opened. A deny rule wins over an allow rule.
    public var denyDomains: [String]
    /// When false, `eval` and `wait --fn` are blocked.
    public var allowEval: Bool

    public init(allowDomains: [String] = [], denyDomains: [String] = [], allowEval: Bool = true) {
        self.allowDomains = allowDomains
        self.denyDomains = denyDomains
        self.allowEval = allowEval
    }

    /// The configuration that allows everything.
    public static let permissive = Self()

    public var isPermissive: Bool { self == .permissive }

    /// Reads the policy environment variables. Lists are separated by commas or whitespace.
    public static func fromEnvironment(_ environment: [String: String]) throws(ABError) -> Self {
        Self(
            allowDomains: list(environment[allowDomainsEnvironmentKey]),
            denyDomains: list(environment[denyDomainsEnvironmentKey]),
            allowEval: try !flag(environment[noEvalEnvironmentKey], name: noEvalEnvironmentKey))
    }

    /// Combines two configurations: the rules of both apply, and eval is allowed only if both allow it.
    public func merging(_ other: Self) -> Self {
        Self(
            allowDomains: Self.unique(allowDomains + other.allowDomains),
            denyDomains: Self.unique(denyDomains + other.denyDomains),
            allowEval: allowEval && other.allowEval)
    }

    private static func list(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        let parts = raw.split { $0 == "," || $0.isWhitespace }.map(String.init)
        return unique(parts)
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { seen.insert($0.lowercased()).inserted }
    }

    private static func flag(_ raw: String?, name: String) throws(ABError) -> Bool {
        switch raw?.lowercased() {
        case nil, "", "0", "false", "no", "off": return false
        case "1", "true", "yes", "on": return true
        default:
            throw ABError(.invalidArguments, "\(name) must be 1, true, yes, on, 0, false, no, or off")
        }
    }
}

/// Applies a `PolicyConfig`: navigation host rules and the eval switch. Pure.
public struct PolicyEngine: Sendable, Equatable {
    public let config: PolicyConfig
    private let allow: [DomainPattern]
    private let deny: [DomainPattern]

    /// The engine that allows everything.
    public static let permissive = Self(config: .permissive, allow: [], deny: [])

    private init(config: PolicyConfig, allow: [DomainPattern], deny: [DomainPattern]) {
        self.config = config
        self.allow = allow
        self.deny = deny
    }

    public init(_ config: PolicyConfig) throws(ABError) {
        var allowPatterns: [DomainPattern] = []
        for text in config.allowDomains {
            allowPatterns.append(try DomainPattern(parsing: text))
        }
        var denyPatterns: [DomainPattern] = []
        for text in config.denyDomains {
            denyPatterns.append(try DomainPattern(parsing: text))
        }
        self.config = config
        self.allow = allowPatterns
        self.deny = denyPatterns
    }

    /// The host rules a URL breaks, or nil when it may be opened.
    ///
    /// `about:` URLs are always allowed. Other URLs without a host (`data:`, `file:`) are allowed only
    /// when there is no allowlist.
    public func violation(forURL text: String) -> String? {
        guard !text.lowercased().hasPrefix("about:") else { return nil }
        guard let host = Self.host(of: text) else {
            return allow.isEmpty ? nil : "the URL has no host and the session has an allowlist"
        }
        if let rule = deny.first(where: { $0.matches(host: host) }) {
            return "\(host) matches the deny rule \(rule)"
        }
        if !allow.isEmpty, !allow.contains(where: { $0.matches(host: host) }) {
            return "\(host) is not on the allowlist"
        }
        return nil
    }

    public func checkNavigation(to url: String) throws(ABError) {
        guard let reason = violation(forURL: url) else { return }
        throw ABError(
            .policyBlocked, "navigation blocked by the session policy: \(reason)",
            hint: "open the session with --allow-domain for this host, or remove the deny rule",
            details: ["url": .string(String(url.prefix(256)))])
    }

    public func checkEval() throws(ABError) {
        guard !config.allowEval else { return }
        throw ABError(
            .policyBlocked, "page scripts are blocked by the session policy",
            hint: "open the session without --no-eval or \(PolicyConfig.noEvalEnvironmentKey)")
    }

    /// The lower-case host of an absolute URL, without a trailing dot. IPv6 hosts keep their brackets.
    static func host(of text: String) -> String? {
        guard let components = URLComponents(string: text), var host = components.host?.lowercased(),
            !host.isEmpty
        else { return nil }
        if host.hasSuffix(".") {
            host.removeLast()
        }
        if host.contains(":"), !host.hasPrefix("[") {
            host = "[" + host + "]"
        }
        return host
    }
}
