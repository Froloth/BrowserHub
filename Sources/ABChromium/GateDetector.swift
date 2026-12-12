public import ABCore

/// What a page shows that can tell a gate from ordinary content. It holds no form values.
public struct GateEvidence: Sendable, Equatable {
    public var title: String
    public var url: String
    /// The `src` of every frame element in the main document.
    public var frameURLs: [String]
    /// The values of `data-ab-gate` attributes in the main document.
    public var markers: [String]
    /// Headings and control labels of the main document, each cut short.
    public var labels: [String]

    public init(
        title: String = "",
        url: String = "",
        frameURLs: [String] = [],
        markers: [String] = [],
        labels: [String] = []
    ) {
        self.title = title
        self.url = url
        self.frameURLs = frameURLs
        self.markers = markers
        self.labels = labels
    }
}

/// Decides whether a page is a CAPTCHA, anti-bot or sign-in gate that only a person may pass.
///
/// The detector only classifies. Nothing in this project answers, clicks through, waits out or works
/// around a gate: a detected gate pauses the agent with `human_required` so a person takes over.
public enum GateDetector {
    /// Hosts that serve nothing but challenges.
    private static let challengeHosts = ["challenges.cloudflare.com"]
    private static let reCaptchaHosts: Set<String> = [
        "google.com", "www.google.com", "recaptcha.net", "www.recaptcha.net"
    ]
    /// Titles of anti-bot interstitial pages, in lower case.
    private static let interstitialTitles: Set<String> = ["just a moment...", "just a moment…"]
    private static let humanCheckPhrase = "verify you are human"

    /// The gate `evidence` shows, or nil for an ordinary page. Pure: no I/O and no clock.
    public static func classify(_ evidence: GateEvidence, tab: TabID? = nil) -> GateInfo? {
        if let marker = evidence.markers.first {
            let kind: GateKind = marker.lowercased() == GateKind.auth.rawValue ? .auth : .captcha
            return GateInfo(kind: kind, marker: "data-ab-gate", tab: tab)
        }
        if let marker = challengeMarker(evidence) {
            return GateInfo(kind: .captcha, marker: marker, tab: tab)
        }
        return nil
    }

    private static func challengeMarker(_ evidence: GateEvidence) -> String? {
        if let host = challengeHost(of: evidence.url) {
            return "url:\(host)"
        }
        for frame in evidence.frameURLs {
            if let host = challengeHost(of: frame) { return "frame:\(host)" }
            if isReCaptchaWidget(frame) { return "frame:recaptcha" }
            if isHCaptchaWidget(frame) { return "frame:hcaptcha" }
        }
        if interstitialTitles.contains(trimmed(evidence.title.lowercased())) {
            return "title:just-a-moment"
        }
        let texts = [evidence.title] + evidence.labels
        if texts.contains(where: { $0.lowercased().contains(humanCheckPhrase) }) {
            return "text:verify-you-are-human"
        }
        return nil
    }

    private static func challengeHost(of url: String) -> String? {
        guard let host = host(of: url) else { return nil }
        return challengeHosts.first { host == $0 || host.hasSuffix("." + $0) }
    }

    /// A visible reCAPTCHA widget. The invisible badge that many ordinary pages load is not a gate.
    private static func isReCaptchaWidget(_ url: String) -> Bool {
        guard let host = host(of: url), reCaptchaHosts.contains(host) else { return false }
        let lowered = url.lowercased()
        return lowered.contains("/recaptcha/") && lowered.contains("/anchor") && !lowered.contains("size=invisible")
    }

    private static func isHCaptchaWidget(_ url: String) -> Bool {
        guard let host = host(of: url), host == "hcaptcha.com" || host.hasSuffix(".hcaptcha.com") else {
            return false
        }
        return !url.lowercased().contains("size=invisible")
    }

    private static func trimmed(_ text: String) -> String {
        var slice = text[...]
        while slice.first?.isWhitespace == true { slice = slice.dropFirst() }
        while slice.last?.isWhitespace == true { slice = slice.dropLast() }
        return String(slice)
    }

    /// The lower-case host of an `http` or `https` URL, without user info and port.
    static func host(of url: String) -> String? {
        let lowered = url.lowercased()
        let rest: Substring
        if lowered.hasPrefix("https://") {
            rest = lowered.dropFirst(8)
        } else if lowered.hasPrefix("http://") {
            rest = lowered.dropFirst(7)
        } else {
            return nil
        }
        let authority = rest.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        let hostAndPort = authority.split(separator: "@").last.map(String.init) ?? ""
        let host = hostAndPort.split(separator: ":").first.map(String.init) ?? ""
        return host.isEmpty ? nil : host
    }
}
