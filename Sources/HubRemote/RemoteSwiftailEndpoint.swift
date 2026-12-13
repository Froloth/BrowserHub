internal import Foundation

/// `remote-swiftail.json`: where the Swiftail node of `browserctl remote serve` is reachable on the tailnet, for the
/// offers of `browserctl remote pair`. `serve` writes it each time the node runs and keeps it when the node stops:
/// a node keeps its name and addresses across runs, so a phone can pair before `serve` starts again.
struct RemoteSwiftailEndpoint: Codable, Sendable, Equatable {
    /// The MagicDNS name, for example `browserhub-mac.tailnet.ts.net`.
    var fqdn: String?
    /// The tailnet addresses, IPv4 and IPv6, as text.
    var addresses: [String]
    var hostname: String
    var port: UInt16
    var updatedAt: Date

    /// The hosts an offer names: the MagicDNS name first, then the IPv4 addresses. IPv6 literals stay out, because
    /// the phone dials a host name or an IPv4 address.
    var offerHosts: [String] {
        let name = fqdn.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
        let ipv4 = addresses.filter { !$0.contains(":") }
        var seen: Set<String> = []
        return ([name].compactMap(\.self) + ipv4).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
