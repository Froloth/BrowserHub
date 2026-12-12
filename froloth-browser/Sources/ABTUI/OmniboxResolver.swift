public import ABCore

/// Where `o` and `:open` go with what was typed. Pure: the same text and template always give the same answer.
public enum OmniboxResolution: Sendable, Equatable {
    /// The text is an address.
    case url(PageURL)
    /// The text is a query, sent to the search template.
    case search(PageURL)
    /// The text names a scheme the browser does not open, or nothing. Never turned into a search.
    case invalid(String)
}

/// Tells an address from a search query, as the address bar of a web browser does.
///
/// An address is text with an explicit scheme, or one word that is `localhost`, an IPv4 address, or a host
/// with a dot, each with an optional port and path. Text with a space, or one word that is no host, is a
/// query. A scheme other than `http`, `https` or `about:blank` is refused, never searched for.
public enum OmniboxResolver {
    public static let defaultSearchTemplate = "https://duckduckgo.com/?q=%s"
    /// The environment variable that sets another search template. `%s` stands for the query.
    public static let searchTemplateVariable = "FROLOTH_BROWSER_SEARCH_URL"
    public static let usage = "usage: open <url or search>"
    public static let invalidScheme = "not an http or https URL"

    public static func resolve(_ input: String, searchTemplate: String = defaultSearchTemplate) -> OmniboxResolution {
        let text = String(input.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed())
        guard !text.isEmpty else { return .invalid(usage) }
        if text.contains(where: \.isWhitespace) { return search(text, template: searchTemplate) }
        if let host = bareHost(of: text) {
            let scheme = host == "localhost" || isIPv4(host) ? "http://" : "https://"
            return (try? PageURL(parsing: scheme + text)).map { .url($0) } ?? .invalid(invalidScheme)
        }
        if hasScheme(text) {
            return TUICommandLine.pageURL(text).map { .url($0) } ?? .invalid(invalidScheme)
        }
        return search(text, template: searchTemplate)
    }

    /// The template from the environment, checked: an `http` or `https` URL with one `%s`.
    public static func searchTemplate(environment: [String: String]) throws(ABError) -> String {
        guard let template = environment[searchTemplateVariable], !template.isEmpty else {
            return defaultSearchTemplate
        }
        guard template.ranges(of: "%s").count == 1,
            (try? PageURL(parsing: template.replacing("%s", with: "query"))) != nil
        else {
            throw ABError(
                .invalidArguments, "\(searchTemplateVariable) is not an http or https URL with one %s",
                hint: "for example \(defaultSearchTemplate)")
        }
        return template
    }

    /// The search URL of `query`: the template with `%s` replaced by the query, percent-encoded.
    public static func searchURL(for query: String, template: String = defaultSearchTemplate) -> PageURL? {
        try? PageURL(parsing: template.replacing("%s", with: queryEncoded(query)))
    }

    /// `text` with every byte but the unreserved ones (`A-Z a-z 0-9 - . _ ~`) as `%XX`.
    static func queryEncoded(_ text: String) -> String {
        let digits = Array("0123456789ABCDEF")
        var encoded = ""
        for byte in text.utf8 {
            if isUnreserved(byte) {
                encoded.append(Character(Unicode.Scalar(byte)))
            } else {
                encoded += "%" + String(digits[Int(byte >> 4)]) + String(digits[Int(byte & 0xF)])
            }
        }
        return encoded
    }

    private static func search(_ query: String, template: String) -> OmniboxResolution {
        searchURL(for: query, template: template).map { .search($0) } ?? .invalid(usage)
    }

    private static func isUnreserved(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"),
            UInt8(ascii: "~"):
            true
        default:
            false
        }
    }

    /// The lower-case host of one word without a scheme, `host[:port][/path]`, when the host is
    /// `localhost`, an IPv4 address or a name with a dot. Nil otherwise.
    static func bareHost(of word: String) -> String? {
        let authority = word.prefix { !"/?#".contains($0) }
        let parts = authority.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let host = parts[0].lowercased()
        if parts.count == 2 {
            let port = parts[1]
            guard !port.isEmpty, port.count <= 5, port.allSatisfy(\.isASCII), port.allSatisfy(\.isNumber) else {
                return nil
            }
        }
        return host == "localhost" || isIPv4(host) || isDottedName(host) ? host : nil
    }

    static func isIPv4(_ host: String) -> Bool {
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4
            && octets.allSatisfy { octet in
                octet.count <= 3 && octet.allSatisfy(\.isASCII) && Int(octet).map { (0...255).contains($0) } == true
            }
    }

    /// A name of two or more labels of letters, digits and inner hyphens, the last with a letter in it.
    private static func isDottedName(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let last = labels.last, last.contains(where: \.isLetter) else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.first != "-" && label.last != "-"
                && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }

    /// True when the word starts with a URL scheme: letters, then letters, digits, `+`, `-` or `.`, then `:`.
    private static func hasScheme(_ word: String) -> Bool {
        guard let colon = word.firstIndex(of: ":") else { return false }
        let scheme = word[..<colon]
        guard let first = scheme.first, first.isASCII, first.isLetter else { return false }
        return scheme.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }
    }
}
