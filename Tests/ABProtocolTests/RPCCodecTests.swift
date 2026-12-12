import ABCore
import ABProtocol
import Foundation
import Testing

@Suite struct RPCCodecTests {
    @Test func requestBytesAreStable() throws {
        let request = RPCRequest(
            id: 2, method: RPCMethod.sessionOpen.rawValue,
            params: try JSONValue(encoding: SessionParams(session: .default)))
        let text = try #require(String(bytes: try RPCCodec.encode(request), encoding: .utf8))
        #expect(text == #"{"id":2,"jsonrpc":"2.0","method":"session.open","params":{"session":"default"}}"#)
        #expect(try RPCCodec.decodeRequest(Array(text.utf8)) == request)
    }

    @Test func successResponseRoundTrip() throws {
        let response = RPCResponse(id: 2, result: ["ok": true])
        let text = try #require(String(bytes: try RPCCodec.encode(response), encoding: .utf8))
        #expect(text == #"{"id":2,"jsonrpc":"2.0","result":{"ok":true}}"#)
        #expect(try RPCCodec.decodeResponse(Array(text.utf8)).get() == ["ok": true])
    }

    @Test func errorResponseCarriesTheFullError() throws {
        let error = ABError(.sessionNotFound, "no session named x", hint: "list sessions")
        let frame = try RPCCodec.encode(RPCResponse(id: 9, error: error))
        let decoded = try RPCCodec.decodeResponse(frame)
        #expect(decoded.id == 9)
        #expect(decoded.error?.code == RPCErrorObject.applicationErrorCode)
        #expect(throws: error) { try decoded.get() }
    }

    @Test(arguments: ["", "not json", "[]", #"{"id":1}"#, #"{"jsonrpc":"1.0","id":1,"method":"hello"}"#])
    func malformedRequestsAreInvalidArguments(text: String) {
        let error = #expect(throws: ABError.self) { try RPCCodec.decodeRequest(Array(text.utf8)) }
        #expect(error?.code == .invalidArguments)
    }

    @Test func malformedResponseIsADaemonError() {
        let error = #expect(throws: ABError.self) { try RPCCodec.decodeResponse(Array("nope".utf8)) }
        #expect(error?.code == .daemonUnreachable)
    }

    @Test func envelopeShape() throws {
        let ok = CLIEnvelope(command: "daemon status", data: ["running": false])
        #expect(
            String(bytes: try JSONCoding.encode(ok), encoding: .utf8)
                == #"{"command":"daemon status","data":{"running":false},"ok":true,"v":1}"#)
        let failed = CLIEnvelope(command: "session close", error: ABError(.sessionNotFound, "no session named x"))
        let failedJSON = #"{"command":"session close","error":{"code":"session_not_found","#
            + #""message":"no session named x","retryable":false},"ok":false,"v":1}"#
        #expect(String(bytes: try JSONCoding.encode(failed), encoding: .utf8) == failedJSON)
    }

    @Test func methodNamesAreUnique() {
        #expect(Set(RPCMethod.allCases.map(\.rawValue)).count == RPCMethod.allCases.count)
    }
}
