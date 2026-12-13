internal import Foundation

struct RemoteUsageError: Error, Equatable, CustomStringConvertible {
    var message: String

    var description: String { message }
}

/// How the bridge reaches the phone.
enum RemoteTransport: String, Equatable, Sendable {
    /// An in-process Swiftail node: outbound WireGuard and DERP from any network, no system Tailscale app.
    case swiftail
    /// A socket on this Mac's own interfaces: the Tailscale app's address, a LAN address or loopback.
    case direct
}

/// What `browserctl remote pair` puts in the offer, and where it listens itself.
struct RemotePairingRoute: Equatable {
    var hosts: [String]
    var port: UInt16
    /// The address `pair` listens on, or nil when the Swiftail node of a running `serve` completes the pairing.
    var bind: String?
}

/// The options of `browserctl remote <command>`.
struct RemoteCLIOptions: Equatable {
    static let defaultPort: UInt16 = 49_588
    static let defaultTTL = 300
    static let ttlRange = 30...3600
    static let defaultHostname = "browserhub-mac"
    static let authKeyVariable = "SWIFTAIL_AUTH_KEY"

    var host: String?
    /// Nil until `--transport` is given: then Swiftail, or the direct socket when `--host` names an address.
    var requestedTransport: RemoteTransport?
    var hostname = Self.defaultHostname
    var authKey: String?
    var port = Self.defaultPort
    var ttl = Self.defaultTTL
    var printOnly = false
    var autoApprove = false
    var requireRemoteSudo = false
    var noRemoteSudo = false
    var positional: [String] = []

    /// Whether a takeover needs a RemoteSudo approval: yes unless `--no-remotesudo`.
    var usesRemoteSudo: Bool { !noRemoteSudo }

    /// Swiftail unless `--transport direct` or `--host` asks for a socket on this Mac.
    var transport: RemoteTransport { requestedTransport ?? (host == nil ? .swiftail : .direct) }

    /// `--auth-key`, else a non-empty `SWIFTAIL_AUTH_KEY`. Nil logs in interactively (or reuses the stored node).
    func resolvedAuthKey(environment: [String: String]) -> String? {
        authKey ?? environment[Self.authKeyVariable].flatMap { $0.isEmpty ? nil : $0 }
    }

    static func parse(_ words: [String]) throws(RemoteUsageError) -> Self {
        var options = Self()
        var index = 0
        while index < words.count {
            let word = words[index]
            if options.setFlag(word) {
                index += 1
            } else if word.hasPrefix("--") {
                guard index + 1 < words.count else { throw RemoteUsageError(message: "\(word) needs a value") }
                try options.set(word, words[index + 1])
                index += 2
            } else {
                options.positional.append(word)
                index += 1
            }
        }
        guard !(options.requireRemoteSudo && options.noRemoteSudo) else {
            throw RemoteUsageError(message: "use either --require-remotesudo or --no-remotesudo")
        }
        guard !(options.requestedTransport == .swiftail && options.host != nil) else {
            throw RemoteUsageError(message: "--host needs --transport direct; Swiftail listens on the tailnet")
        }
        return options
    }

    private mutating func setFlag(_ word: String) -> Bool {
        switch word {
        case "--print-only": printOnly = true
        case "--auto-approve": autoApprove = true
        case "--require-remotesudo": requireRemoteSudo = true
        case "--no-remotesudo": noRemoteSudo = true
        default: return false
        }
        return true
    }

    private mutating func set(_ name: String, _ value: String) throws(RemoteUsageError) {
        switch name {
        case "--host", "--bind":
            guard !value.isEmpty, !value.contains(",") else { throw RemoteUsageError(message: "\(name) needs an IP") }
            host = value
        case "--port":
            guard let number = UInt16(value), number != 0 else {
                throw RemoteUsageError(message: "--port needs a number from 1 to 65535")
            }
            port = number
        case "--ttl":
            guard let seconds = Int(value), Self.ttlRange.contains(seconds) else {
                throw RemoteUsageError(message: "--ttl needs seconds from 30 to 3600")
            }
            ttl = seconds
        case "--transport", "--hostname", "--auth-key":
            try setSwiftail(name, value)
        default:
            throw RemoteUsageError(message: "unknown option \(name)")
        }
    }

    private mutating func setSwiftail(_ name: String, _ value: String) throws(RemoteUsageError) {
        switch name {
        case "--transport":
            guard let requested = RemoteTransport(rawValue: value) else {
                throw RemoteUsageError(message: "--transport needs swiftail or direct")
            }
            requestedTransport = requested
        case "--hostname":
            guard Self.isValidHostname(value) else {
                throw RemoteUsageError(message: "--hostname needs 1 to 63 letters, digits or inner hyphens")
            }
            hostname = value
        default:
            guard !value.isEmpty, !value.contains(where: \.isWhitespace) else {
                throw RemoteUsageError(message: "--auth-key needs a Tailscale auth key")
            }
            authKey = value
        }
    }

    /// Where to listen and which addresses the offer names. Without `--host` it is the Tailscale address, so only
    /// the tailnet reaches the bridge; `--host 0.0.0.0` listens everywhere and offers every reachable address.
    func addresses(
        interfaces: [RemoteNetworkAddresses.Interface]
    ) throws(RemoteUsageError) -> (bind: String, offer: [String]) {
        let tailscale = RemoteNetworkAddresses.tailscaleAddresses(in: interfaces)
        guard let host else {
            guard let first = tailscale.first else {
                throw RemoteUsageError(
                    message: "no Tailscale address was found: run `browserctl remote serve` once so Swiftail records "
                        + "its tailnet address, connect the Tailscale app, or pass --host <LAN IPv4>")
            }
            return (first, [first])
        }
        guard host == "0.0.0.0" else { return (host, [host]) }
        let reachable = tailscale + RemoteNetworkAddresses.lanAddresses(in: interfaces)
        guard !reachable.isEmpty else { throw RemoteUsageError(message: "no reachable IPv4 address was found") }
        return (host, reachable)
    }

    /// The offer's hosts and port. Swiftail's recorded endpoint wins when `--host` is absent; otherwise, or before
    /// `serve` recorded one, `pair` listens itself on ``addresses(interfaces:)``.
    func pairingRoute(
        endpoint: RemoteSwiftailEndpoint?, interfaces: [RemoteNetworkAddresses.Interface]
    ) throws(RemoteUsageError) -> RemotePairingRoute {
        if transport == .swiftail, let endpoint, !endpoint.offerHosts.isEmpty {
            return RemotePairingRoute(hosts: endpoint.offerHosts, port: endpoint.port, bind: nil)
        }
        let direct = try addresses(interfaces: interfaces)
        return RemotePairingRoute(hosts: direct.offer, port: port, bind: direct.bind)
    }

    /// A DNS label as Tailscale takes it for a machine name.
    static func isValidHostname(_ name: String) -> Bool {
        guard (1...63).contains(name.count), name.first != "-", name.last != "-" else { return false }
        return name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }
    }
}
