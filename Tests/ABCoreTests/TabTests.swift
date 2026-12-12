import ABCore
import Foundation
import Testing

@Suite struct TabTests {
    @Test(arguments: ["t1", "t2", "t42", "t999999999"])
    func validTabIDsParseAndRoundTrip(raw: String) throws {
        let parsed = try TabID(parsing: raw)
        #expect(parsed.rawValue == raw)
        #expect(parsed.description == raw)
        let bytes = try JSONCoding.encode(parsed)
        let decoded = try JSONCoding.decode(TabID.self, from: bytes)
        #expect(decoded == parsed)
    }

    @Test(arguments: ["", "t", "t0", "t01", "t-1", "1", "e1", "@t1", "T1", "t1000000000", "t1a"])
    func invalidTabIDsFailWithInvalidArguments(raw: String) {
        let error = #expect(throws: ABError.self) { try TabID(parsing: raw) }
        #expect(error?.code == .invalidArguments)
        #expect(error?.code.exitCode == .usage)
    }

    @Test func tabIDsCompareNumericallyNotLexicographically() throws {
        let t2 = try TabID(parsing: "t2")
        let t10 = try TabID(parsing: "t10")
        #expect(t2 < t10)
    }

    @Test func tabInfoEncodesWithoutNilOpener() throws {
        let info = TabInfo(id: .first, url: "https://example.test/", title: "Example", active: true)
        let value = try JSONValue(encoding: info)
        #expect(value["id"] == .string("t1"))
        #expect(value["active"] == .bool(true))
        #expect(value["opener"] == nil)

        let child = TabInfo(
            id: try TabID(number: 2), url: "https://example.test/popup", title: "Popup", active: false, opener: .first)
        let childDecoded = try JSONValue(encoding: child).decode(TabInfo.self)
        #expect(childDecoded == child)
    }
}
