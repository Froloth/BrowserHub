internal import Foundation

struct RemoteUsageError: Error, Equatable, CustomStringConvertible {
    var message: String

    var description: String { message }
}

/// The options of `browserctl remote <command>`.
struct RemoteCLIOptions: Equatable {
    static let defaultPort: UInt16 = 49_588
    static let defaultTTL = 300
    static let ttlRange = 30...3600

    var host: String?
    var port = Self.defaultPort
    var ttl = Self.defaultTTL
    var printOnly = false
    var autoApprove = false
    var requireRemoteSudo = false
    var noRemoteSudo = false
    var positional: [String] = []

    /// Whether a takeover needs a RemoteSudo approval: yes unless `--no-remotesudo`.
    var usesRemoteSudo: Bool { !noRemoteSudo }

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
        default:
            throw RemoteUsageError(message: "unknown option \(name)")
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
                    message: "no Tailscale address (100.64.0.0/10 on utun) was found; connect Tailscale or pass "
                        + "--host <LAN IPv4>")
            }
            return (first, [first])
        }
        guard host == "0.0.0.0" else { return (host, [host]) }
        let reachable = tailscale + RemoteNetworkAddresses.lanAddresses(in: interfaces)
        guard !reachable.isEmpty else { throw RemoteUsageError(message: "no reachable IPv4 address was found") }
        return (host, reachable)
    }
}
