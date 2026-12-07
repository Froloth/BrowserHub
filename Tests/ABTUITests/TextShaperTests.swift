import ABTUI
import Testing

@Suite struct GraphemeWidthTests {
    struct Sample: Sendable, CustomTestStringConvertible {
        var text: String
        var width: Int
        var note: String

        var testDescription: String { note }
    }

    static let graphemes: [Sample] = [
        Sample(text: "a", width: 1, note: "ASCII letter"),
        Sample(text: "~", width: 1, note: "last printable ASCII"),
        Sample(text: " ", width: 1, note: "space"),
        Sample(text: "\u{07}", width: 0, note: "bell"),
        Sample(text: "\u{1B}", width: 0, note: "escape"),
        Sample(text: "\u{7F}", width: 0, note: "delete"),
        Sample(text: "\r\n", width: 0, note: "CRLF"),
        Sample(text: "é", width: 1, note: "precomposed Latin"),
        Sample(text: "e\u{301}", width: 1, note: "base with combining acute"),
        Sample(text: "\u{301}", width: 0, note: "combining mark alone"),
        Sample(text: "\u{200D}", width: 0, note: "zero width joiner alone"),
        Sample(text: "\u{FE0F}", width: 0, note: "variation selector alone"),
        Sample(text: "한", width: 2, note: "Hangul syllable"),
        Sample(text: "\u{1112}", width: 2, note: "Hangul leading jamo"),
        Sample(text: "\u{1161}", width: 0, note: "Hangul vowel jamo"),
        Sample(text: "\u{1112}\u{1161}\u{11AB}", width: 2, note: "conjoining jamo syllable"),
        Sample(text: "中", width: 2, note: "CJK unified ideograph"),
        Sample(text: "ｆ", width: 2, note: "fullwidth Latin"),
        Sample(text: "ｱ", width: 1, note: "halfwidth katakana"),
        Sample(text: "カ", width: 2, note: "katakana"),
        Sample(text: "ひ", width: 2, note: "hiragana"),
        Sample(text: "、", width: 2, note: "CJK punctuation"),
        Sample(text: "…", width: 1, note: "ellipsis"),
        Sample(text: "─", width: 1, note: "box drawing"),
        Sample(text: "•", width: 1, note: "bullet"),
        Sample(text: "😀", width: 2, note: "emoji"),
        Sample(text: "❤️", width: 2, note: "emoji presentation selector"),
        Sample(text: "👍🏽", width: 2, note: "skin tone modifier"),
        Sample(text: "👨‍👩‍👧‍👦", width: 2, note: "ZWJ family"),
        Sample(text: "🧑‍💻", width: 2, note: "ZWJ profession"),
        Sample(text: "🇰🇷", width: 2, note: "regional indicator pair"),
        Sample(text: "1️⃣", width: 2, note: "keycap")
    ]

    @Test(arguments: graphemes)
    func graphemeWidthMatchesTheTable(sample: Sample) throws {
        #expect(sample.text.count == 1, "a sample is one grapheme")
        let grapheme = try #require(sample.text.first)
        #expect(GraphemeWidth.width(of: grapheme) == sample.width)
    }

    @Test func stringWidthAddsUpGraphemes() {
        #expect(GraphemeWidth.width(of: "가나다 hello") == 12)
        #expect(GraphemeWidth.width(of: "日本語") == 6)
        #expect(GraphemeWidth.width(of: "a👨‍👩‍👧‍👦b🇰🇷") == 6)
        #expect(GraphemeWidth.width(of: "") == 0)
    }

    @Test func rangeTablesAreSortedAndDisjoint() {
        for table in [GraphemeWidthTables.zeroWidth, GraphemeWidthTables.wide] {
            for (previous, next) in zip(table, table.dropFirst()) {
                #expect(previous.upperBound < next.lowerBound)
            }
        }
    }
}

@Suite struct TextShaperTests {
    private static func lines(_ text: String, _ width: Int, limit: Int = 0) -> [String] {
        TextShaper.shape(text, maxWidth: width, lineLimit: limit).lines.map(\.text)
    }

    @Test func wrapsAtSpacesAndDropsTheSpaceAtTheBreak() {
        let shaped = TextShaper.shape("The quick brown fox", maxWidth: 10)
        #expect(shaped.lines.map(\.text) == ["The quick", "brown fox"])
        #expect(shaped.lines.map(\.cols) == [9, 9])
        #expect(shaped.usedCols == 9)
        #expect(shaped.maxWidth == 10)
        #expect(!shaped.isTruncated)
    }

    @Test func hangulBreaksBetweenSyllablesAndNeverSplitsOne() {
        #expect(Self.lines("안녕하세요 세계", 7) == ["안녕하", "세요 세", "계"])
        // Seven columns hold three syllables: the fourth would be cut in half.
        #expect(TextShaper.shape("안녕하세요", maxWidth: 7).lines.map(\.cols) == [6, 4])
    }

    @Test func cjkAndKanaBreakBetweenAnyTwoGraphemes() {
        #expect(Self.lines("日本語のテキスト", 6) == ["日本語", "のテキ", "スト"])
        #expect(Self.lines("中文abc中文", 5) == ["中文", "abc中", "文"])
    }

    @Test func emojiSequencesStayWhole() {
        #expect(Self.lines("👨‍👩‍👧‍👦 family 🇰🇷", 9) == ["👨‍👩‍👧‍👦 family", "🇰🇷"])
        #expect(Self.lines("👍🏽👍🏽👍🏽", 4) == ["👍🏽👍🏽", "👍🏽"])
    }

    @Test func aWordLongerThanTheLineIsCutAtTheLineEnd() {
        #expect(Self.lines("abcdefghij", 4) == ["abcd", "efgh", "ij"])
        #expect(Self.lines("ab abcdefghij", 4) == ["ab", "abcd", "efgh", "ij"])
    }

    @Test func newlinesStartParagraphsAndIndentationIsKept() {
        #expect(Self.lines("one\n  two\n\nfour", 20) == ["one", "  two", "", "four"])
        #expect(Self.lines("", 20) == [""])
    }

    @Test func textThatFitsReportsAnUnboundedWidth() {
        let shaped = TextShaper.shape("short", maxWidth: 40)
        #expect(shaped.usedCols == 5)
        #expect(shaped.maxWidth == TextShaper.unbounded)
        #expect(shaped.reusableFrom == 5)
    }

    @Test func lineLimitFillsTheLastLineAndEndsWithAnEllipsis() {
        let shaped = TextShaper.shape("hello world again", maxWidth: 8, lineLimit: 1)
        #expect(shaped.lines.map(\.text) == ["hello w…"])
        #expect(shaped.usedCols == 8)
        #expect(shaped.isTruncated)
        #expect(shaped.reusableFrom == 8)
        #expect(Self.lines("one two three four five", 9, limit: 2) == ["one two", "three fo…"])
        #expect(Self.lines("가나다라마바사", 7, limit: 1) == ["가나다…"])
        #expect(Self.lines("fits", 8, limit: 1) == ["fits"])
        #expect(Self.lines("first\nsecond", TextShaper.unbounded, limit: 1) == ["first…"])
    }

    @Test func controlCharactersNeverReachALine() {
        #expect(Self.lines("a\u{1B}[31mb\u{07}c", 20) == ["a[31mbc"])
        #expect(Self.lines("tab\there", 20) == ["tab here"])
    }

    /// The claim the cache rests on: a text wrapped at `W` wraps the same at every width from the
    /// columns it used up to `W`.
    @Test(arguments: [
        "The quick brown fox jumps over the lazy dog",
        "안녕하세요 세계, 터미널에서 한글 줄바꿈을 확인합니다",
        "日本語のテキストを折り返します。",
        "mixed 한글 and English with 👨‍👩‍👧‍👦 and 🇰🇷 flags",
        "averyveryverylongwordwithoutanyspaces and short",
        "trailing spaces   \n  indented second paragraph"
    ])
    func aWrappedBoxIsValidDownToItsUsedColumns(text: String) {
        for width in 3...30 {
            let wide = TextShaper.shape(text, maxWidth: width)
            guard wide.maxWidth != TextShaper.unbounded else { continue }
            for narrower in wide.reusableFrom...width {
                let narrow = TextShaper.shape(text, maxWidth: narrower)
                #expect(narrow.lines == wide.lines, "wrapped at \(width), asked at \(narrower)")
            }
        }
    }
}

@Suite struct TextLayoutCacheTests {
    private static let paragraph = "The quick brown fox jumps over the lazy dog"

    @Test func aBoxWrappedAtWServesEveryWidthDownToItsUsedColumns() {
        var cache = TextLayoutCache()
        let first = cache.shape(TextShapeRequest(text: Self.paragraph, maxWidth: 20))
        #expect(first.lines.map(\.text) == ["The quick brown fox", "jumps over the lazy", "dog"])
        #expect(first.usedCols == 19)
        #expect(cache.misses == 1)

        for width in [19, 20] {
            let reused = cache.shape(TextShapeRequest(text: Self.paragraph, maxWidth: width))
            #expect(reused == first)
        }
        #expect(cache.hits == 2)
        #expect(cache.count == 1)

        // Narrower than the used columns and wider than the wrap width both need new shapes.
        _ = cache.shape(TextShapeRequest(text: Self.paragraph, maxWidth: 18))
        _ = cache.shape(TextShapeRequest(text: Self.paragraph, maxWidth: 21))
        #expect(cache.misses == 3)
        #expect(cache.count == 3)
    }

    @Test func textThatFitsIsShapedOnceForEveryWiderWidth() {
        var cache = TextLayoutCache()
        for width in [40, 5, 12, 400, TextShaper.unbounded] {
            _ = cache.shape(TextShapeRequest(text: "short", maxWidth: width))
        }
        #expect(cache.misses == 1)
        #expect(cache.hits == 4)
        _ = cache.shape(TextShapeRequest(text: "short", maxWidth: 4))
        #expect(cache.misses == 2)
    }

    @Test func lineLimitIsPartOfTheKey() {
        var cache = TextLayoutCache()
        _ = cache.shape(TextShapeRequest(text: Self.paragraph, maxWidth: 20))
        _ = cache.shape(TextShapeRequest(text: Self.paragraph, maxWidth: 20, lineLimit: 1))
        #expect(cache.misses == 2)
    }

    @Test func evictsTheLeastRecentlyUsedEntry() {
        var cache = TextLayoutCache(capacity: 2)
        let first = TextShapeRequest(text: "first")
        let second = TextShapeRequest(text: "second")
        let third = TextShapeRequest(text: "third")
        _ = cache.shape(first)
        _ = cache.shape(second)
        _ = cache.shape(first)
        _ = cache.shape(third)
        #expect(cache.count == 2)
        #expect(cache.contains(first))
        #expect(!cache.contains(second))
        #expect(cache.contains(third))
    }

    @Test func holdsExactly4096EntriesAndEvictsInInsertionOrder() {
        #expect(TextLayoutCache.defaultCapacity == 4096)
        var cache = TextLayoutCache()
        for index in 0..<4096 {
            _ = cache.shape(TextShapeRequest(text: "row \(index)"))
        }
        #expect(cache.count == 4096)
        #expect(cache.contains(TextShapeRequest(text: "row 0")))

        _ = cache.shape(TextShapeRequest(text: "row 4096"))
        _ = cache.shape(TextShapeRequest(text: "row 4097"))
        #expect(cache.count == 4096)
        #expect(!cache.contains(TextShapeRequest(text: "row 0")))
        #expect(!cache.contains(TextShapeRequest(text: "row 1")))
        #expect(cache.contains(TextShapeRequest(text: "row 2")))
        #expect(cache.contains(TextShapeRequest(text: "row 4097")))
    }

    @Test func aRunIsReproducible() {
        func run() -> [Bool] {
            var cache = TextLayoutCache(capacity: 8)
            var generator = SeededGenerator(seed: 7)
            var trace: [Bool] = []
            for _ in 0..<400 {
                let request = TextShapeRequest(text: "text \(Int.random(in: 0..<24, using: &generator))")
                trace.append(cache.contains(request))
                _ = cache.shape(request)
            }
            return trace
        }
        let first = run()
        let second = run()
        #expect(first == second)
    }
}
