import ABCore
import ABFixtureServer
import Testing

@testable import ABChromium

/// The gates of sites people use every day, classified from what the site itself shows. The classifier
/// only names a gate; nothing here answers one. No browser runs in this suite.
@Suite struct RealWorldGateTests {
    private static func classify(_ evidence: GateEvidence) -> GateInfo? {
        GateDetector.classify(evidence, tab: .first)
    }

    @Test func alibabaSlidersAndPunishPagesAreCaptchaGates() {
        let punish = "https://www.aliexpress.com/_____tmd_____/punish?x5secdata=xd0d&x5step=2"
        let cases: [(GateEvidence, String)] = [
            (GateEvidence(url: punish), "url:alibaba-punish"),
            (GateEvidence(url: "https://ko.aliexpress.com//_____tmd_____/punish"), "url:alibaba-punish"),
            (GateEvidence(url: "https://login.taobao.com/x/punish?x5secdata=abc"), "url:alibaba-punish"),
            // The slider AliExpress adds over a page that already loaded.
            (GateEvidence(title: "AliExpress", url: "https://www.aliexpress.com/item/1.html", frameURLs: [punish]),
             "frame:alibaba-punish"),
            (GateEvidence(frameURLs: ["https://g.alicdn.com/sd/nocaptcha/index.html"]), "frame:alibaba-captcha"),
            (GateEvidence(frameURLs: ["https://cf.aliyun.com/nc/slider?token=1"]), "frame:alibaba-captcha"),
            (GateEvidence(frameURLs: ["https://static.geetest.com/v4/widget.html"]), "frame:geetest"),
            (GateEvidence(title: "Shop", labels: ["Please slide to verify"]), "text:slide-to-verify"),
            (GateEvidence(title: "Slide To Verify"), "text:slide-to-verify"),
            (GateEvidence(labels: ["슬라이드하여 인증해 주세요"]), "text:slide-to-verify"),
            (GateEvidence(texts: ["Sorry, we have detected unusual traffic from your network."]),
             "text:unusual-traffic"),
            (GateEvidence(labels: ["Our systems have detected unusual traffic from your computer network."]),
             "text:unusual-traffic")
        ]
        for (evidence, marker) in cases {
            #expect(Self.classify(evidence) == GateInfo(kind: .captcha, marker: marker, tab: .first), "\(marker)")
        }
    }

    @Test func naverCaptchasAndAkamaiRefusalsAreCaptchaGates() {
        let akamaiTexts = [
            #"You don't have permission to access "http://shop.example/" on this server."#, "Reference #18.abc"
        ]
        let cases: [(GateEvidence, String)] = [
            (GateEvidence(title: "네이버", labels: ["자동입력 방지 문자"]), "text:naver-captcha"),
            (GateEvidence(title: "자동입력방지"), "text:naver-captcha"),
            (GateEvidence(url: "https://nid.naver.com/login/ext/captcha.nhn?key=1"), "url:naver-captcha"),
            (GateEvidence(title: "보안 절차", url: "https://nid.naver.com/user2/help/protect"),
             "text:naver-security"),
            (GateEvidence(labels: ["보안 절차를 통과해 주세요"], texts: ["아래 CAPTCHA 문자를 입력하세요."]),
             "text:naver-security"),
            (GateEvidence(title: "Access Denied", labels: ["Access Denied"], texts: akamaiTexts),
             "text:akamai-access-denied"),
            (GateEvidence(title: " access denied ", texts: ["https://errors.edgesuite.net/18.abc"]),
             "text:akamai-access-denied"),
            (GateEvidence(title: "Access Denied", texts: ["You don’t have permission to access this page."]),
             "text:akamai-access-denied")
        ]
        for (evidence, marker) in cases {
            #expect(Self.classify(evidence) == GateInfo(kind: .captcha, marker: marker, tab: .first), "\(marker)")
        }
    }

    @Test func taobaoChallengesTakePriorityOverEmbeddedSignIn() {
        let search = "https://s.taobao.com/search"
        let login = "https://login.taobao.com/member/login.jhtml?style=mini"
        let punish = "https://s.taobao.com/_____tmd_____/punish"
        #expect(Self.classify(GateEvidence(url: search, frameURLs: [login, punish]))
            == GateInfo(kind: .captcha, marker: "frame:alibaba-punish", tab: .first))
        #expect(Self.classify(GateEvidence(url: search, frameURLs: [login]))
            == GateInfo(kind: .auth, marker: "frame:login.taobao.com", tab: .first))
        #expect(Self.classify(GateEvidence(url: search)) == nil)
        #expect(Self.classify(GateEvidence(url: login))
            == GateInfo(kind: .auth, marker: "url:login.taobao.com", tab: .first))
        #expect(Self.classify(GateEvidence(frameURLs: ["https://accounts.google.com/"])) == nil)
        #expect(Self.classify(GateEvidence(frameURLs: ["https://accounts.google.com/ServiceLogin"]))?.marker
            == "frame:accounts.google.com")
    }

    @Test func onlyDedicatedSignInPagesAreAuthGates() {
        let walls: [(String, String)] = [
            ("https://nid.naver.com/nidlogin.login?mode=form&url=https://blog.naver.com/", "url:nid.naver.com/nidlogin"),
            ("https://NID.naver.com/nidlogin.login", "url:nid.naver.com/nidlogin"),
            ("https://login.aliexpress.com/?return_url=x", "url:login.aliexpress.com"),
            ("https://accounts.google.com/v3/signin/identifier?continue=x", "url:accounts.google.com/v3/signin"),
            ("https://accounts.google.com/ServiceLogin?hl=ko", "url:accounts.google.com/servicelogin"),
            ("https://accounts.kakao.com/login/?continue=x#pageLogin", "url:accounts.kakao.com/login")
        ]
        for (url, marker) in walls {
            let evidence = GateEvidence(title: "로그인", url: url, labels: ["로그인", "아이디", "비밀번호"])
            #expect(Self.classify(evidence) == GateInfo(kind: .auth, marker: marker, tab: .first), "\(url)")
            #expect(GateDetector.signInWallMarker(url) == marker)
        }
        // A CAPTCHA on a sign-in page is named as what it is.
        let both = GateEvidence(url: walls[0].0, labels: ["자동입력 방지 문자"])
        #expect(Self.classify(both)?.kind == .captcha)
    }

    /// A page that merely offers to sign in, mentions a CAPTCHA or was refused by anything else is an
    /// ordinary page: the agent is not paused on it.
    @Test func ordinaryPagesWithSignInLinksAndSimilarWordsAreNotGates() {
        let pages = [
            GateEvidence(title: "NAVER", url: "https://www.naver.com/", labels: ["로그인", "Sign in", "회원가입"]),
            GateEvidence(title: "네이버 블로그", url: "https://blog.naver.com/PostList.naver", labels: ["로그인"]),
            GateEvidence(title: "AliExpress", url: "https://www.aliexpress.com/", labels: ["Sign in", "Register"]),
            GateEvidence(title: "Google", url: "https://www.google.com/?next=accounts.google.com/v3/signin"),
            GateEvidence(url: "https://accounts.google.com/"),
            GateEvidence(url: "https://myaccount.google.com/security"),
            GateEvidence(url: "https://accounts.kakao.com/weblogin/account/info"),
            GateEvidence(url: "https://nid.naver.com/user2/help/myInfo"),
            GateEvidence(url: "https://nid.naver.com.evil.test/nidlogin.login"),
            GateEvidence(url: "https://evil.test/login.aliexpress.com/"),
            GateEvidence(url: "https://shop.test/?return=/_____tmd_____/punish"),
            // The words of a challenge in the running text of an article are not a challenge.
            GateEvidence(title: "Blog", texts: ["Some sites ask you to slide to verify before a purchase."]),
            GateEvidence(title: "뉴스", texts: ["자동입력 방지 문자를 도입한 사이트가 늘었다.", "보안 절차가 강화된다."]),
            GateEvidence(title: "Traffic report", labels: ["Unusual traffic on the bridge"]),
            GateEvidence(title: "보안 절차 안내", url: "https://help.shop.test/security"),
            GateEvidence(title: "Access Denied", url: "https://intranet.test/", texts: ["Ask your administrator."]),
            GateEvidence(title: "Docs", texts: ["You don't have permission to access this folder."]),
            GateEvidence(frameURLs: ["https://ae01.alicdn.com/kf/banner.html", "https://www.aliexpress.com/ad"]),
            GateEvidence(frameURLs: ["https://notgeetest.com/widget", "https://evil.test/?u=geetest.com"])
        ]
        for page in pages {
            #expect(Self.classify(page) == nil, "\(page)")
        }
    }

    @Test func aURLIsSplitIntoItsLowerCaseHostAndPath() {
        #expect(GateDetector.location(of: "https://User@NID.Naver.com:443/NidLogin.login?x=/y#z")
            == GateDetector.WebLocation(host: "nid.naver.com", path: "/nidlogin.login"))
        #expect(GateDetector.location(of: "http://a.test") == GateDetector.WebLocation(host: "a.test", path: ""))
        #expect(GateDetector.location(of: "about:blank") == nil)
        #expect(GateDetector.host(of: "https://a.test/b") == "a.test")
    }

    @Test func evidenceKeepsTheBodyTextTheScriptRead() {
        let value: JSONValue = [
            "title": "Access Denied", "url": "https://shop.test/", "frames": ["https://a.test/"],
            "markers": [], "labels": ["Access Denied"], "texts": ["You don't have permission to access it.", 7]
        ]
        let evidence = BrowserPage.gateEvidence(from: value)
        #expect(evidence.texts == ["You don't have permission to access it."])
        #expect(evidence.labels == ["Access Denied"] && evidence.frameURLs == ["https://a.test/"])
        #expect(GateDetector.classify(evidence)?.marker == "text:akamai-access-denied")
        // An older answer without body text is still evidence.
        #expect(BrowserPage.gateEvidence(from: ["title": "T", "url": "https://a.test/"]).texts.isEmpty)
        // The script reads text, never what a field holds.
        for forbidden in [".value", "password", "getAttribute('value')"] {
            #expect(!BrowserPage.gateEvidenceScript.contains(forbidden), "\(forbidden)")
        }
    }
}

/// Pages that look like the gates of real sites, served locally. Nothing on them can be answered.
enum RealWorldGatePages {
    static func routes(path: String, port _: Int) -> FixtureResponse? {
        switch path {
        case "/akamai.html": FixtureResponse(body: akamai)
        case "/shop.html": FixtureResponse(body: shop)
        case "/_____tmd_____/punish": FixtureResponse(body: "<!doctype html><title>Captcha Interception</title>")
        default: nil
        }
    }

    /// The page Akamai answers a refused visitor with, as it is served: the sentence is loose text in the body.
    static let akamai = """
        <HTML><HEAD>
        <TITLE>Access Denied</TITLE>
        </HEAD><BODY>
        <H1>Access Denied</H1>

        You don't have permission to access "http&#58;&#47;&#47;shop&#46;example&#47;" on this server.<P>
        Reference&#32;&#35;18&#46;7d3e1202&#46;1700000000&#46;1a2b3c
        <P>https&#58;&#47;&#47;errors&#46;edgesuite&#46;net&#47;18&#46;7d3e1202&#46;1700000000&#46;1a2b3c</P>
        </BODY>
        </HTML>
        """

    /// An ordinary shop page with a sign-in link and filled fields. The values of its fields are the
    /// words of a challenge, so reading a value would wrongly find a gate.
    static let shop = """
        <!doctype html>
        <html lang="ko">
        <head><meta charset="utf-8"><title>Shop</title></head>
        <body>
          <a href="/login">로그인</a> <a href="/login">Sign in</a>
          <h1>오늘의 상품</h1>
          <p>무료 배송 상품을 만나 보세요.</p>
          <p>메모 <textarea id="note">slide to verify unusual traffic from your network</textarea></p>
          <p><input id="query" value="자동입력 방지 unusual traffic from your network"></p>
          <div id="editable" contenteditable="true">unusual traffic from your network</div>
        </body>
        </html>
        """
}

/// The same gates read from a real browser: the evidence script finds them, and only them.
@Suite(.enabled(if: TestBrowser.executable != nil, "no Chromium-family browser is installed"), .serialized)
struct RealWorldGateIntegrationTests {
    private static func withPage(_ body: (BrowserPage, FixtureServer) async throws -> Void) async throws {
        let server = try await FixtureServer.start(group: TestBrowser.group, routes: RealWorldGatePages.routes)
        do {
            try await TestBrowser.with { browser in
                try await body(try await browser.activePage(), server)
            }
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }

    @Test func anAkamaiRefusalAndAPunishPageAreFoundAsServed() async throws {
        try await Self.withPage { page, server in
            _ = try await page.open(try PageURL(parsing: server.url("/akamai.html")))
            #expect(await page.detectGate()
                == GateInfo(kind: .captcha, marker: "text:akamai-access-denied", tab: page.tabID))
            let evidence = try #require(await page.gateEvidence())
            #expect(evidence.texts.contains { $0.contains("You don't have permission to access") })
            #expect(evidence.texts.contains { $0.contains("errors.edgesuite.net") })

            _ = try await page.open(try PageURL(parsing: server.url("/_____tmd_____/punish?x5secdata=abc")))
            #expect(await page.detectGate()?.marker == "url:alibaba-punish")
        }
    }

    /// A slider a script adds after the page loaded is found by the next look at the page, and a field
    /// that holds the words of a challenge is not: no form value is read.
    @Test func aSliderAddedAfterLoadIsFoundAndFieldValuesAreNeverRead() async throws {
        try await Self.withPage { page, server in
            _ = try await page.open(try PageURL(parsing: server.url("/shop.html")))
            #expect(await page.detectGate() == nil)
            let ordinary = try #require(await page.gateEvidence())
            #expect(ordinary.texts == ["무료 배송 상품을 만나 보세요."])
            #expect(!(ordinary.labels + ordinary.texts).contains { $0.contains("unusual traffic") })

            let caption = #"<div id="nc"><span class="nc-lang-cnt" data-nc-lang="SLIDE">"#
                + "Please slide to verify</span></div>"
            let addCaption = "document.body.insertAdjacentHTML('beforeend', '\(caption)')"
            _ = try await page.eval(expression: addCaption)
            #expect(await page.detectGate()?.marker == "text:slide-to-verify")

            _ = try await page.eval(expression: "document.getElementById('nc').remove()")
            #expect(await page.detectGate() == nil)
            let addFrame = "(() => { const frame = document.createElement('iframe');"
                + " frame.src = '/_____tmd_____/punish?x5secdata=abc'; document.body.append(frame); })()"
            _ = try await page.eval(expression: addFrame)
            #expect(await page.detectGate()
                == GateInfo(kind: .captcha, marker: "frame:alibaba-punish", tab: page.tabID))
        }
    }
}
