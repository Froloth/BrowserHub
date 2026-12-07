import ABCore
import ABProtocol
import Foundation
import Testing

@Suite struct DiagnosticsProtocolTests {
    private static func record() -> NetworkRecord {
        var record = NetworkRecord(
            requestId: "1", url: "https://api.example.test/v1?token=abc&page=2&API_KEY=k#frag", method: "GET",
            timestampMs: 1_796_637_224_766, tab: .first)
        record.status = 200
        record.mimeType = "application/json"
        record.resourceType = "Fetch"
        record.encodedDataLength = 42
        record.finished = true
        record.requestHeaders = [
            HTTPHeader(name: "Authorization", value: "Bearer secret-token-123"),
            HTTPHeader(name: "Cookie", value: "sid=s3cr3t; theme=dark"),
            HTTPHeader(name: "X-Api-Key", value: "key-456"),
            HTTPHeader(name: "Accept", value: "application/json")
        ]
        record.responseHeaders = [
            HTTPHeader(name: "Set-Cookie", value: "api_session=sess-789; Path=/"),
            HTTPHeader(name: "Proxy-Authorization", value: "Basic cHJveHk="),
            HTTPHeader(name: "Content-Type", value: "application/json")
        ]
        return record
    }

    private static func encoded(_ value: JSONValue) throws -> String {
        String(bytes: try JSONCoding.encode(value), encoding: .utf8) ?? ""
    }

    @Test func harDocumentsFollowTheHAR12Shape() throws {
        let document = HARBuilder.document([Self.record()], showSensitive: false, creatorVersion: "test")
        let log = try #require(document["log"])
        #expect(log["version"] == "1.2")
        #expect(log["creator"]?["name"] == "froloth-browser")
        #expect(log["creator"]?["version"] == "test")
        let entries = try #require(log["entries"]?.arrayValue)
        #expect(entries.count == 1)
        let entry = entries[0]
        #expect(entry["startedDateTime"] == "2026-12-07T09:53:44.766Z")
        for key in ["request", "response", "cache", "timings", "time"] {
            #expect(entry[key] != nil, "missing \(key)")
        }
        #expect(entry["request"]?["method"] == "GET")
        #expect(entry["response"]?["status"] == 200)
        #expect(entry["response"]?["content"]?["mimeType"] == "application/json")
        #expect(entry["response"]?["content"]?["size"] == 42)
    }

    @Test func harExportRedactsCredentialHeadersCookiesAndQueryTokensByDefault() throws {
        let text = try Self.encoded(HARBuilder.document([Self.record()], showSensitive: false, creatorVersion: "t"))
        for secret in ["secret-token-123", "s3cr3t", "key-456", "sess-789", "cHJveHk=", "token=abc", "API_KEY=k"] {
            #expect(!text.contains(secret), "leaked \(secret)")
        }
        #expect(text.contains("application/json"))
        let entry = try #require(
            HARBuilder.document([Self.record()], showSensitive: false, creatorVersion: "t")["log"]?["entries"]?
                .arrayValue?.first)
        #expect(entry["request"]?["url"] == "https://api.example.test/v1?token=[REDACTED]&page=2&API_KEY=[REDACTED]#frag")
        let cookies = try #require(entry["request"]?["cookies"]?.arrayValue)
        #expect(cookies.map { $0["name"] } == ["sid", "theme"])
        #expect(cookies.allSatisfy { $0["value"] == "[REDACTED]" })
        #expect(entry["response"]?["cookies"]?.arrayValue?.first?["name"] == "api_session")
        let query = try #require(entry["request"]?["queryString"]?.arrayValue)
        #expect(query.first?["value"] == "[REDACTED]")
        #expect(query.dropFirst().first?["value"] == "2")
    }

    @Test func harExportKeepsSensitiveValuesOnlyWhenAsked() throws {
        let text = try Self.encoded(HARBuilder.document([Self.record()], showSensitive: true, creatorVersion: "t"))
        for secret in ["secret-token-123", "s3cr3t", "key-456", "sess-789", "token=abc"] {
            #expect(text.contains(secret), "missing \(secret)")
        }
        #expect(HARBuilder.redactQuery(in: "https://a.test/") == "https://a.test/")
        #expect(HARBuilder.redactQuery(in: "https://a.test/?q=1&code=9") == "https://a.test/?q=1&code=[REDACTED]")
    }

    @Test func iso8601TimestampsAreUTCWithMilliseconds() {
        #expect(HARBuilder.iso8601(milliseconds: 0) == "1970-01-01T00:00:00.000Z")
        #expect(HARBuilder.iso8601(milliseconds: -1) == "1969-12-31T23:59:59.999Z")
        #expect(HARBuilder.iso8601(milliseconds: 951_782_400_000) == "2000-02-29T00:00:00.000Z")
        #expect(HARBuilder.iso8601(milliseconds: 4_102_444_799_001) == "2099-12-31T23:59:59.001Z")
    }

    @Test func diagnosticsParamsMatchTheCommandCatalog() throws {
        let checks: [(RPCMethod, any Encodable)] = [
            (.networkHar, NetworkHarParams(session: .default, tab: .first, path: "/tmp/x.har", showSensitive: true)),
            (.traceStart, TraceStartParams(session: .default, categories: ["toplevel"])),
            (.traceStop, TraceStopParams(session: .default, path: "/tmp/t.json")),
            (.recordStart, SessionParams(session: .default)),
            (.recordStop, RecordStopParams(session: .default, path: "/tmp/r.json")),
            (.recordStatus, SessionParams(session: .default))
        ]
        for (method, params) in checks {
            try CommandCatalog.validate(try JSONValue(encoding: params), for: method)
        }
    }

    @Test func redactedStepsNeverCarryValuesAndRecordingsRoundTrip() throws {
        var secret = RecordedStep(method: .pageFill)
        secret.target = .css("input[name=password]")
        secret.secretEnv = "AB_SECRET"
        secret.redacted = true
        var typed = RecordedStep(method: .pageType, tab: .first)
        typed.target = .elementRef(3)
        typed.text = "hello"
        var opened = RecordedStep(method: .pageOpen)
        opened.url = try PageURL(parsing: "https://example.test/login")
        let recording = ActionRecording(steps: [opened, secret, typed])
        let bytes = try JSONCoding.encode(recording)
        let text = String(bytes: bytes, encoding: .utf8) ?? ""
        #expect(text.contains(#""version":1"#))
        #expect(text.contains(#""secretEnv":"AB_SECRET""#))
        #expect(!text.contains(#""value""#))
        #expect(secret.isRedacted)
        #expect(!typed.isRedacted)
        #expect(try ActionRecording.decode(bytes) == recording)
    }

    @Test func recordingsOfOtherVersionsOrShapesAreRejected() {
        for text in [#"{"version":2,"steps":[]}"#, #"{"steps":[]}"#, "not json", #"{"version":1}"#] {
            #expect(throws: ABError.self, "\(text)") {
                try ActionRecording.decode(Array(text.utf8))
            }
        }
        let error = #expect(throws: ABError.self) {
            try ActionRecording.decode(Array(#"{"version":9,"steps":[]}"#.utf8))
        }
        #expect(error?.code == .invalidArguments)
        #expect(error?.message.contains("version 9") == true)
    }
}
