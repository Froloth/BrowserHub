internal import Darwin

/// The Mac's IPv4 addresses, for the pairing offer and the listener.
///
/// The bridge listens on the Tailscale address by default, so only devices on the owner's tailnet can reach it.
/// A LAN address or `0.0.0.0` is used only when the owner passes it with `--host`.
enum RemoteNetworkAddresses {
    struct Interface: Sendable, Equatable {
        var name: String
        /// The address in host byte order.
        var address: UInt32

        var dottedQuad: String { RemoteNetworkAddresses.dottedQuad(address) }
    }

    /// Every IPv4 address of an interface that is up.
    static func interfaces() -> [Interface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var found: [Interface] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let socketAddress = entry.pointee.ifa_addr,
                  socketAddress.pointee.sa_family == UInt8(AF_INET),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0
            else { continue }
            let raw = socketAddress.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            found.append(Interface(name: String(cString: entry.pointee.ifa_name), address: UInt32(bigEndian: raw)))
        }
        return found
    }

    /// Tailscale's CGNAT range, `100.64.0.0/10`.
    static func isTailscale(_ address: UInt32) -> Bool {
        address & 0xFFC0_0000 == 0x6440_0000
    }

    /// The addresses Tailscale gives this Mac: `100.64.0.0/10` on a `utun` interface.
    static func tailscaleAddresses(in interfaces: [Interface]) -> [String] {
        interfaces
            .filter { $0.name.hasPrefix("utun") && isTailscale($0.address) }
            .map(\.dottedQuad)
    }

    /// Addresses other devices can reach: not loopback, not link-local and not Tailscale's.
    static func lanAddresses(in interfaces: [Interface]) -> [String] {
        interfaces
            .filter { $0.address >> 24 != 127 && $0.address >> 16 != 0xA9FE && !isTailscale($0.address) }
            .map(\.dottedQuad)
    }

    static func dottedQuad(_ address: UInt32) -> String {
        [24, 16, 8, 0].map { String(address >> UInt32($0) & 0xFF) }.joined(separator: ".")
    }
}
