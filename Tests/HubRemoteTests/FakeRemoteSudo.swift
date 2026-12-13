import Darwin
import Foundation
@testable import HubRemote
import Synchronization

/// The RemoteSudo wire fixture recorded by Wave 1B: requests and responses, alternating, one JSON object a line.
enum WireFixtures {
    static func lines() throws -> [Data] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/remotesudo-wire.jsonl")
        return try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n")
            .map { Data($0.utf8) }
    }

    static func object(_ data: Data) throws -> NSDictionary {
        guard let object = try JSONSerialization.jsonObject(with: data) as? NSDictionary else {
            throw TestTimeout(what: "a JSON object")
        }
        return object
    }

    /// The fixture answer with the id of `request` and, for an approval, its digest.
    static func answer(_ fixture: Data, to request: Data) throws -> Data {
        let sent = try object(request)
        guard let answer = try object(fixture).mutableCopy() as? NSMutableDictionary else { return fixture }
        answer["id"] = sent["id"]
        let digest = (sent["authorizeAction"] as? NSDictionary)?["parametersDigest"]
        if let approved = (answer["actionAuthorized"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary,
           let digest {
            approved["parametersDigest"] = digest
            answer["actionAuthorized"] = approved
        }
        return try JSONSerialization.data(withJSONObject: answer)
    }
}

/// A RemoteSudo stand-in on a Unix socket in `/tmp`: one framed request and one framed answer per connection.
final class FakeRemoteSudo: Sendable {
    let path = "/tmp/hr-\(UUID().uuidString.prefix(8)).sock"
    private let listener: Int32
    private let received = Mutex<[Data]>([])

    /// Serves `answers.count` connections, the n-th with `answers[n]` applied to its request.
    init(answers: [@Sendable (Data) throws -> Data]) throws {
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(listener, generic, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(listener, 4) == 0 else { throw TestTimeout(what: "a listening socket") }
        let descriptor = listener
        DispatchQueue.global().async { [self] in
            for answer in answers {
                let connection = accept(descriptor, nil, nil)
                guard connection >= 0 else { return }
                if let request = Self.readFrame(connection) {
                    self.received.withLock { $0.append(request) }
                    if let reply = try? answer(request) { Self.writeFrame(connection, reply) }
                }
                close(connection)
            }
        }
    }

    /// The requests in the order they arrived.
    var requests: [Data] { received.withLock { $0 } }

    func stop() {
        close(listener)
        unlink(path)
    }

    private static func readFrame(_ descriptor: Int32) -> Data? {
        guard let header = readExactly(descriptor, 4) else { return nil }
        return readExactly(descriptor, header.reduce(0) { $0 << 8 | Int($1) })
    }

    private static func readExactly(_ descriptor: Int32, _ count: Int) -> Data? {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let chunk = data.withUnsafeMutableBytes { buffer in
                buffer.baseAddress.map { read(descriptor, $0 + offset, buffer.count - offset) } ?? -1
            }
            guard chunk > 0 else { return nil }
            offset += chunk
        }
        return data
    }

    private static func writeFrame(_ descriptor: Int32, _ payload: Data) {
        let framed = withUnsafeBytes(of: UInt32(payload.count).bigEndian) { Data($0) } + payload
        _ = framed.withUnsafeBytes { buffer in
            buffer.baseAddress.map { write(descriptor, $0, buffer.count) }
        }
    }
}
