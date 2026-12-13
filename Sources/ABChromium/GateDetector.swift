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
    /// Short runs of body text: the text directly in the body and paragraphs that hold no form control.
    public var texts: [String]

    public init(
        title: String = "",
        url: String = "",
        frameURLs: [String] = [],
        markers: [String] = [],
        labels: [String] = [],
        texts: [String] = []
    ) {
        self.title = title
        self.url = url
        self.frameURLs = frameURLs
        self.markers = markers
        self.labels = labels
        self.texts = texts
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
        if let marker = challengeMarker(evidence) ?? siteChallengeMarker(evidence) {
            return GateInfo(kind: .captcha, marker: marker, tab: tab)
        }
        if let marker = signInWallMarker(evidence.url) {
            return GateInfo(kind: .auth, marker: marker, tab: tab)
        }
        for frame in evidence.frameURLs {
            if let marker = signInWallMarker(frame, embedded: true) {
                return GateInfo(kind: .auth, marker: marker, tab: tab)
            }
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
        location(of: url)?.host
    }

    /// The lower-case host and path of an `http` or `https` URL. The path starts with `/` or is empty.
    static func location(of url: String) -> WebLocation? {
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
        let path = rest.dropFirst(authority.count).prefix { $0 != "?" && $0 != "#" }
        return host.isEmpty ? nil : WebLocation(host: host, path: String(path))
    }

    struct WebLocation: Sendable, Equatable {
        var host: String
        var path: String
    }
}

// MARK: - Gates of particular sites

/// Challenges and sign-in walls of sites people use every day. Each rule names what the site itself
/// shows; none of them is answered here.
extension GateDetector {
    /// The path of the page Alibaba sites (AliExpress, Taobao, Alibaba.com) send a visitor to for a slider.
    private static let alibabaPunishPath = "/_____tmd_____/punish"
    private static let alibabaHosts = [
        "aliexpress.com", "aliexpress.us", "alibaba.com", "alicdn.com", "aliyun.com", "taobao.com", "tmall.com"
    ]
    private static let alibabaWidgetWords = ["captcha", "nocaptcha", "/nc/", "punish"]
    /// What a slider challenge asks for, in the title, a heading or a control. Lower case.
    private static let sliderPhrases = ["slide to verify", "슬라이드하여 인증"]
    /// How Alibaba and Google word a block of automated traffic. An article that merely mentions unusual
    /// traffic does not say whose it is.
    private static let trafficPhrase = "unusual traffic from your"
    /// Naver's label of its CAPTCHA, without spaces.
    private static let naverCaptchaPhrase = "자동입력방지"
    private static let naverSecurityPhrase = "보안절차"
    private static let naverSignInHost = "nid.naver.com"
    private static let captchaWords = ["captcha", "캡차", "보안문자", naverCaptchaPhrase]
    private static let akamaiPhrases = ["don't have permission to access", "errors.edgesuite.net"]

    /// Pages that exist only to sign in. A page that merely links to its sign-in page is not one, so only
    /// the host and the start of the path decide; an empty path list means every page of the host.
    private static let signInWalls: [(host: String, paths: [String])] = [
        (naverSignInHost, ["/nidlogin"]),
        ("login.aliexpress.com", []),
        ("login.taobao.com", []),
        ("accounts.google.com", ["/v3/signin", "/signin/", "/servicelogin", "/interactivelogin"]),
        ("accounts.kakao.com", ["/login"])
    ]

    static func siteChallengeMarker(_ evidence: GateEvidence) -> String? {
        if isAlibabaPunish(evidence.url) { return "url:alibaba-punish" }
        for frame in evidence.frameURLs {
            if isAlibabaPunish(frame) { return "frame:alibaba-punish" }
            if isHost(frame, in: ["geetest.com"]) { return "frame:geetest" }
            if isAlibabaCaptchaWidget(frame) { return "frame:alibaba-captcha" }
        }
        let shown = ([evidence.title] + evidence.labels).map(folded)
        if shown.contains(where: { text in sliderPhrases.contains { text.contains($0) } }) {
            return "text:slide-to-verify"
        }
        let all = shown + evidence.texts.map(folded)
        if all.contains(where: { $0.contains(trafficPhrase) }) { return "text:unusual-traffic" }
        return naverMarker(evidence, shown: shown, all: all) ?? akamaiMarker(evidence, texts: all)
    }

    /// Naver's CAPTCHA by its label in the title, a heading or a control, or its security step when the
    /// page also names a CAPTCHA or is Naver's own sign-in host. Body text alone never decides: an article
    /// may explain either.
    private static func naverMarker(_ evidence: GateEvidence, shown: [String], all: [String]) -> String? {
        let compact = shown.map { $0.filter { !$0.isWhitespace } }
        if compact.contains(where: { $0.contains(naverCaptchaPhrase) }) { return "text:naver-captcha" }
        let onSignInHost = host(of: evidence.url) == naverSignInHost
        if onSignInHost, evidence.url.lowercased().contains("captcha") { return "url:naver-captcha" }
        guard compact.contains(where: { $0.contains(naverSecurityPhrase) }) else { return nil }
        let namesCaptcha = all.contains { text in
            let packed = text.filter { !$0.isWhitespace }
            return captchaWords.contains { packed.contains($0) }
        }
        return onSignInHost || namesCaptcha ? "text:naver-security" : nil
    }

    /// The page Akamai answers with when it refuses a visitor: the title alone is too common to decide.
    private static func akamaiMarker(_ evidence: GateEvidence, texts: [String]) -> String? {
        guard trimmed(evidence.title.lowercased()) == "access denied" else { return nil }
        let refused = texts.contains { text in akamaiPhrases.contains { text.contains($0) } }
        return refused ? "text:akamai-access-denied" : nil
    }

    static func signInWallMarker(_ url: String, embedded: Bool = false) -> String? {
        guard let location = location(of: url) else { return nil }
        for wall in signInWalls where wall.host == location.host {
            let path = wall.paths.first { location.path.hasPrefix($0) }
            guard wall.paths.isEmpty || path != nil else { return nil }
            return embedded ? "frame:\(wall.host)" : "url:\(wall.host)\(path ?? "")"
        }
        return nil
    }

    private static func isAlibabaPunish(_ url: String) -> Bool {
        guard let location = location(of: url) else { return false }
        return location.path.contains(alibabaPunishPath) || url.lowercased().contains("punish?x5secdata")
    }

    /// A frame of Alibaba's own CAPTCHA (`nc`, noCaptcha) on one of its hosts.
    private static func isAlibabaCaptchaWidget(_ url: String) -> Bool {
        guard isHost(url, in: alibabaHosts) else { return false }
        let lowered = url.lowercased()
        return alibabaWidgetWords.contains { lowered.contains($0) }
    }

    private static func isHost(_ url: String, in hosts: [String]) -> Bool {
        guard let host = host(of: url) else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Lower case, with the typographic apostrophe as the plain one.
    private static func folded(_ text: String) -> String {
        text.lowercased().replacing("’", with: "'")
    }
}
