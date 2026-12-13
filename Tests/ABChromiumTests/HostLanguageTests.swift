import ABCore
import Testing

@testable import ABChromium

/// The language a launch gives the browser: the host's own, read from the options, `BROWSERHUB_LANG` or the
/// Mac, in that order. No browser runs here.
@Suite struct HostLanguageTests {
    private static func options(language: String? = nil, environment: [String: String] = [:]) -> ChromiumLaunchOptions {
        ChromiumLaunchOptions(
            executable: BrowserExecutable(path: "/chrome", source: .explicit), userDataDirectory: "/profiles/a",
            environment: environment, language: language)
    }

    private static func languageFlags(_ arguments: [String]) -> [String] {
        arguments.filter { $0.hasPrefix("--lang=") || $0.hasPrefix("--accept-lang=") }
    }

    @Test func theOptionsThenTheEnvironmentThenTheMacNameTheLanguage() {
        let mac = ["ko-KR", "en-US"]
        let environment = ["BROWSERHUB_LANG": "ja_JP.UTF-8"]
        #expect(ChromiumArguments.language(of: Self.options(), preferred: mac) == "ko-KR")
        #expect(ChromiumArguments.language(of: Self.options(environment: environment), preferred: mac) == "ja-JP")
        let explicit = Self.options(language: "fr-CA", environment: environment)
        #expect(ChromiumArguments.language(of: explicit, preferred: mac) == "fr-CA")
        // What names no language is passed over, down to the fallback.
        let unusable = Self.options(language: "", environment: ["BROWSERHUB_LANG": "C"])
        #expect(ChromiumArguments.language(of: unusable, preferred: mac) == "ko-KR")
        #expect(ChromiumArguments.language(of: unusable, preferred: ["POSIX"]) == "en-US")
        #expect(ChromiumArguments.language(of: Self.options(), preferred: []) == "en-US")
        #expect(ChromiumArguments.languageVariable == "BROWSERHUB_LANG")
    }

    @Test func aLanguageIsNormalizedToALanguageAndARegion() {
        let cases: [(String, String?)] = [
            ("ko-KR", "ko-KR"), ("ko_KR", "ko-KR"), ("en_US.UTF-8", "en-US"), ("EN-us", "en-US"), ("ko", "ko"),
            ("zh-Hans-CN", "zh-CN"), ("zh-Hant", "zh"), ("sr_RS@latin", "sr-RS"), ("es-419", "es-419"),
            ("fil-PH", "fil-PH"), ("C", nil), ("POSIX", nil), ("", nil), ("k0-KR", nil), ("-KR", nil),
            ("en US", nil), ("한국어", nil)
        ]
        for (raw, expected) in cases {
            #expect(ChromiumArguments.normalizedLanguage(raw) == expected, "\(raw)")
        }
    }

    @Test func theCommandLineCarriesTheSameLanguageTwiceAndNothingElseChanges() {
        let korean = ChromiumArguments.make(Self.options(language: "ko-KR"))
        #expect(Self.languageFlags(korean) == ["--lang=ko-KR", "--accept-lang=ko-KR"])
        let fromEnvironment = ChromiumArguments.make(Self.options(environment: ["BROWSERHUB_LANG": "en_US"]))
        #expect(Self.languageFlags(fromEnvironment) == ["--lang=en-US", "--accept-lang=en-US"])
        #expect(korean.filter { !$0.contains("lang=") } == fromEnvironment.filter { !$0.contains("lang=") })
        // With nothing given, the flags name what this Mac prefers, whatever that is.
        let host = ChromiumArguments.language(of: Self.options())
        #expect(ChromiumArguments.normalizedLanguage(host) == host)
        let hostFlags = Self.languageFlags(ChromiumArguments.make(Self.options()))
        #expect(hostFlags == ["--lang=\(host)", "--accept-lang=\(host)"])
        // The language is the host's; AutomationControlled is disabled and no flag overrides the user agent.
        for arguments in [korean, fromEnvironment] {
            #expect(!arguments.contains { $0.hasPrefix("--user-agent") })
            #expect(arguments.contains("--disable-blink-features=AutomationControlled"))
        }
    }
}
