internal import Darwin
internal import Foundation
internal import Security

/// One request and one response over RemoteSudo's Unix socket: a 4-byte big-endian length, then UTF-8 JSON, in
/// each direction, one request per connection. The connection stays open while the person decides.
enum RemoteSudoSocket {
    static let maxPayloadLength = 2_097_152
    /// The RemoteSudo Mac app, signed by the owner's team.
    static let serverRequirement =
        #"identifier "dev.oozoofrog.RemoteSudoMac" and anchor apple generic"#
        + #" and certificate leaf[subject.OU] = "HY47J4787Q""#

    struct Options: Sendable {
        var path: String
        /// Checks that the server runs as this user and is the signed RemoteSudo app. Off only in tests.
        var verifiesServer = true
        /// How long to wait for the answer, which includes the person's approval.
        var timeoutSeconds = 180
    }

    static func roundTrip(_ payload: Data, options: Options) throws(RemoteSudoError) -> Data {
        guard payload.count <= maxPayloadLength else { throw .malformedResponse("the request is too large") }
        let descriptor = try connect(options)
        defer { close(descriptor) }
        if options.verifiesServer { try verifyServer(descriptor) }
        var framed = withUnsafeBytes(of: UInt32(payload.count).bigEndian) { Data($0) }
        framed.append(payload)
        try writeAll(descriptor, framed)
        let header = try readExactly(descriptor, count: 4)
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        guard length <= maxPayloadLength else { throw .malformedResponse("the response is too large") }
        return try readExactly(descriptor, count: length)
    }

    static func connect(_ options: Options) throws(RemoteSudoError) -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(options.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw .unavailable("the RemoteSudo socket path is too long")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw .unavailable("cannot create a socket") }
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: options.timeoutSeconds, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                Darwin.connect(descriptor, generic, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            close(descriptor)
            throw .unavailable("RemoteSudo is not running (no socket at its path)")
        }
        return descriptor
    }

    /// The server must run as this user and be the RemoteSudo app signed by team HY47J4787Q.
    static func verifyServer(_ descriptor: Int32) throws(RemoteSudoError) {
        var credentials = xucred()
        var length = socklen_t(MemoryLayout<xucred>.size)
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERCRED, &credentials, &length) == 0,
              credentials.cr_uid == getuid()
        else { throw .untrustedServer("the socket's server runs as another user") }
        var token = audit_token_t()
        length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0 else {
            throw .untrustedServer("cannot read the server's audit token")
        }
        let attributes = [kSecGuestAttributeAudit as String: withUnsafeBytes(of: &token) { Data($0) }]
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess,
              let code,
              SecRequirementCreateWithString(serverRequirement as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        else { throw .untrustedServer("the socket's server is not the signed RemoteSudo app") }
    }

    private static func writeAll(_ descriptor: Int32, _ data: Data) throws(RemoteSudoError) {
        var offset = 0
        while offset < data.count {
            let count = data.withUnsafeBytes { buffer in
                buffer.baseAddress.map { Darwin.write(descriptor, $0 + offset, buffer.count - offset) } ?? -1
            }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw .unavailable("lost the connection to RemoteSudo") }
            offset += count
        }
    }

    private static func readExactly(_ descriptor: Int32, count: Int) throws(RemoteSudoError) -> Data {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let received = data.withUnsafeMutableBytes { buffer in
                buffer.baseAddress.map { read(descriptor, $0 + offset, count - offset) } ?? -1
            }
            if received < 0, errno == EINTR { continue }
            if received < 0, errno == EAGAIN { throw .timedOut }
            guard received > 0 else { throw .unavailable("RemoteSudo closed the connection") }
            offset += received
        }
        return data
    }
}
