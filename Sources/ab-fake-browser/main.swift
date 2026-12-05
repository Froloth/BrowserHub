import ABCore
import Foundation

// A stand-in for a Chromium browser in tests. It speaks just enough of the DevTools pipe protocol for
// the daemon to start, use and stop a session: commands arrive on descriptor 3, replies leave on 4,
// and every message ends with a NUL byte.
//
// With AB_FAKE_BROWSER_LINGER=1 it stays alive after its pipe closes, like a browser that hangs when
// its parent dies.

let input = FileHandle(fileDescriptor: 3)
let output = FileHandle(fileDescriptor: 4)
let lingers = ProcessInfo.processInfo.environment["AB_FAKE_BROWSER_LINGER"] == "1"
var framer = DelimitedFramer(delimiter: DelimitedFramer.nul, maxFrameLength: 1 << 20)

func reply(to message: JSONValue, result: JSONValue) throws {
    guard let id = message["id"] else { return }
    var response: [String: JSONValue] = ["id": id, "result": result]
    if let session = message["sessionId"] {
        response["sessionId"] = session
    }
    try output.write(contentsOf: Data(try JSONCoding.encode(JSONValue.object(response)) + [DelimitedFramer.nul]))
}

reading: while true {
    let data = input.availableData
    if data.isEmpty { break }
    guard let frames = try? framer.append(Array(data)) else { break }
    for frame in frames {
        guard let message = try? JSONCoding.decode(JSONValue.self, from: frame) else { continue }
        switch message["method"]?.stringValue {
        case "Browser.getVersion":
            try reply(
                to: message,
                result: ["product": "FakeBrowser/1.0", "protocolVersion": "1.3", "userAgent": "ab-fake-browser"])
        case "Browser.close":
            try reply(to: message, result: [:])
            exit(0)
        default:
            try reply(to: message, result: [:])
        }
    }
}

while lingers {
    sleep(3600)
}
