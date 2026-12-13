internal import ABRemote
internal import ABSystem
internal import Darwin
internal import Foundation

/// `browserctl remote`: pair a BrowserHubMobile phone and serve its handoff sessions.
public enum RemoteCLI {
    public static let usage = """
        usage: browserctl remote pair [--transport swiftail|direct] [--host <ip>] [--port <port>] [--ttl <seconds>]
                                      [--print-only] [--auto-approve]
               browserctl remote serve [--transport swiftail|direct] [--hostname <name>] [--auth-key <key>]
                                       [--host <ip>] [--port <port>] [--require-remotesudo | --no-remotesudo]
               browserctl remote devices
               browserctl remote revoke <device-uuid>

          pair     writes a one-time offer (default 300 s) to remote-offer.json, prints its browserhub://pair link
                   and QR code and, unless --print-only or a server already listens on the port, listens until a
                   phone pairs or the offer expires. Without --auto-approve an interactive terminal confirms the
                   six-digit code the phone shows.
          serve    listens for paired phones (port \(RemoteCLIOptions.defaultPort)) and completes pairings of a live
                   offer. A takeover needs a RemoteSudo approval unless --no-remotesudo.
                   The default transport, swiftail, runs an in-process Tailscale node named --hostname (default
                   \(RemoteCLIOptions.defaultHostname)) that phones reach from any network, without the Tailscale app.
                   It prints a login URL once, or logs in with --auth-key or \(RemoteCLIOptions.authKeyVariable).
          devices  lists the paired phones without their keys.
          revoke   refuses a paired phone from now on.

        Without --host, pair offers the Swiftail node's name and address that serve recorded in
        remote-swiftail.json, and serve completes the pairing. --transport direct (implied by --host) listens on this
        Mac's Tailscale address (100.64.0.0/10) instead; --host 0.0.0.0 listens on every interface. The files live
        in BROWSERHUB_HOME, owner-only; the node's identity stays in its swiftail folder.
        """

    /// Runs `browserctl remote <arguments>` and returns the exit status: 0 ok, 1 failure, 64 usage.
    public static func run(_ arguments: [String]) async -> Int32 {
        do {
            guard let command = arguments.first else { throw RemoteUsageError(message: "name a remote command") }
            let options = try RemoteCLIOptions.parse(Array(arguments.dropFirst()))
            switch command {
            case "pair": return try await pair(options)
            case "serve": return try await serve(options)
            case "devices": return try devices()
            case "revoke": return try revoke(options)
            case "help", "--help", "-h":
                print(usage)
                return 0
            default: throw RemoteUsageError(message: "unknown remote command \(command)")
            }
        } catch let error as RemoteUsageError {
            RemoteConsole.error("error: \(error.message)\n\n\(usage)")
            return 64
        } catch {
            RemoteConsole.error("error: \(error)")
            return 1
        }
    }

    private static func pair(_ options: RemoteCLIOptions) async throws -> Int32 {
        let store = try RemoteHostStore.resolve(
            environment: CurrentProcess.environment, userHome: CurrentProcess.userHomeDirectory)
        let identity = try store.loadOrCreateIdentity()
        let route = try options.pairingRoute(
            endpoint: options.transport == .swiftail ? try store.loadSwiftailEndpoint() : nil,
            interfaces: RemoteNetworkAddresses.interfaces())
        let expiresAt = Date().addingTimeInterval(TimeInterval(options.ttl))
        let offer = try RemotePairingResponder(identity: identity).makeOffer(
            macName: macName, hosts: route.hosts, port: route.port, expiresAt: expiresAt)
        try store.saveOffer(offer)
        let link = offer.deepLinkURL().absoluteString
        if let modules = RemoteQRCode.modules(for: link) {
            print(RemoteQRCode.render(modules, colored: isatty(STDOUT_FILENO) != 0))
        }
        print(link)
        RemoteConsole.say("Scan with BrowserHubMobile. The offer works once and expires in \(options.ttl) s.")
        guard !options.printOnly else { return 0 }
        guard let bind = route.bind else {
            RemoteConsole.say(
                "Keep `browserctl remote serve` running: its Swiftail node completes the pairing at "
                    + "\(route.hosts.joined(separator: ", ")) port \(route.port).")
            return 0
        }
        let confirm = options.autoApprove || isatty(STDIN_FILENO) == 0 ? nil : RemoteConsole.confirmPairing
        let server = RemoteBridgeServer(
            configuration: try configuration(options, host: bind, store: store, identity: identity, confirm: confirm))
        do {
            _ = try await server.start()
        } catch {
            RemoteConsole.say(
                "Port \(options.port) is in use; a running `browserctl remote serve` completes the pairing.")
            return 0
        }
        return await waitForPairing(server, store: store, offer: offer)
    }

    private static func waitForPairing(
        _ server: RemoteBridgeServer, store: RemoteHostStore, offer: RemotePairingOffer
    ) async -> Int32 {
        let expiry = Task {
            try? await Task.sleep(for: .seconds(max(offer.expiresAt.timeIntervalSinceNow, 0)))
            await server.stop()
        }
        var paired: PairedMobileDevice?
        for await event in server.events {
            if case .paired(let device) = event {
                paired = device
                break
            }
        }
        expiry.cancel()
        await server.stop()
        guard let paired else {
            if (try? store.loadOffer())?.offerID == offer.offerID { store.deleteOffer() }
            RemoteConsole.error("The pairing offer expired.")
            return 1
        }
        RemoteConsole.say(
            "Paired \(paired.name) (\(paired.id.uuidString)). Run `browserctl remote serve` for its sessions.")
        return 0
    }

    private static func serve(_ options: RemoteCLIOptions) async throws -> Int32 {
        let store = try RemoteHostStore.resolve(
            environment: CurrentProcess.environment, userHome: CurrentProcess.userHomeDirectory)
        let identity = try store.loadOrCreateIdentity()
        guard options.transport == .direct else { return try await serveSwiftail(options, store, identity) }
        let addresses = try options.addresses(interfaces: RemoteNetworkAddresses.interfaces())
        let server = RemoteBridgeServer(
            configuration: try configuration(
                options, host: addresses.bind, store: store, identity: identity, confirm: nil))
        let port = try await server.start()
        RemoteConsole.say(
            "Listening on \(addresses.bind):\(port) (\(approvalNote(options))). Ctrl-C stops and hands every "
                + "session back.")
        await RemoteConsole.waitForTermination()
        await server.stop()
        return 0
    }

    /// `serve` over the in-process Swiftail node: runs until Ctrl-C or until the node fails.
    private static func serveSwiftail(
        _ options: RemoteCLIOptions, _ store: RemoteHostStore, _ identity: RemoteHostIdentity
    ) async throws -> Int32 {
        let server = RemoteBridgeServer(
            configuration: try configuration(
                options, host: options.hostname, store: store, identity: identity, confirm: nil))
        let host = RemoteSwiftailHost(
            store: store,
            settings: .init(
                hostname: options.hostname, authKey: options.resolvedAuthKey(environment: CurrentProcess.environment),
                port: options.port),
            server: server, report: RemoteConsole.say)
        try await host.start()
        RemoteConsole.say(
            "Swiftail node \(options.hostname) is starting (\(approvalNote(options))); phones reach tailnet port "
                + "\(options.port). Ctrl-C stops and hands every session back.")
        let signals = Task {
            await RemoteConsole.waitForTermination()
            await host.stop()
        }
        let failure = await host.waitUntilStopped()
        signals.cancel()
        await signals.value
        guard let failure else { return 0 }
        RemoteConsole.error("error: the Swiftail node stopped: \(failure)")
        return 1
    }

    private static func approvalNote(_ options: RemoteCLIOptions) -> String {
        options.usesRemoteSudo ? "RemoteSudo approves each takeover" : "no RemoteSudo approval"
    }

    private static func devices() throws -> Int32 {
        let store = try RemoteHostStore.resolve(
            environment: CurrentProcess.environment, userHome: CurrentProcess.userHomeDirectory)
        let listing = try store.loadRegistry().devices.map(RemoteDeviceListing.init)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        print(String(bytes: try encoder.encode(listing), encoding: .utf8) ?? "[]")
        return 0
    }

    private static func revoke(_ options: RemoteCLIOptions) throws -> Int32 {
        guard options.positional.count == 1, let id = UUID(uuidString: options.positional[0]) else {
            throw RemoteUsageError(message: "revoke needs one device UUID (see `browserctl remote devices`)")
        }
        let store = try RemoteHostStore.resolve(
            environment: CurrentProcess.environment, userHome: CurrentProcess.userHomeDirectory)
        guard try store.updateRegistry({ $0.revoke(id: id) }) else {
            RemoteConsole.error("No paired device has the id \(id.uuidString).")
            return 1
        }
        print("Revoked \(id.uuidString). A connection it has open ends when it reconnects.")
        return 0
    }

    private static func configuration(
        _ options: RemoteCLIOptions, host: String, store: RemoteHostStore, identity: RemoteHostIdentity,
        confirm: (@Sendable (String, PairedMobileDevice) async -> Bool)?
    ) throws -> RemoteBridgeConfiguration {
        let gate: (any RemoteApprovalGate)? = options.usesRemoteSudo
            ? RemoteSudoApprovalClient(
                options: RemoteSudoSocket.Options(
                    path: RemoteSudoApprovalClient.defaultSocketPath(userHome: CurrentProcess.userHomeDirectory)))
            : nil
        let context = RemoteBridgeContext(
            macName: macName,
            daemon: try RemoteDaemonClientLink.make(environment: CurrentProcess.environment),
            gate: gate,
            log: RemoteConsole.log)
        return RemoteBridgeConfiguration(
            host: host, port: options.port, store: store, identity: identity, context: context,
            confirmPairing: confirm)
    }

    private static var macName: String {
        RemoteDeviceName.sanitized(Host.current().localizedName ?? ProcessInfo.processInfo.hostName)
    }
}

/// A paired phone as `devices` prints it: the fingerprint of its signing key, never the key.
private struct RemoteDeviceListing: Encodable {
    var id: UUID
    var name: String
    var pairedAt: Date
    var lastSeenAt: Date?
    var revoked: Bool
    var signingKeySHA256: String

    init(_ device: PairedMobileDevice) {
        id = device.id
        name = device.name
        pairedAt = device.pairedAt
        lastSeenAt = device.lastSeenAt
        revoked = device.revoked
        signingKeySHA256 = RemoteCrypto.sha256Hex(device.signingKey)
    }
}

/// Terminal I/O of the remote commands.
enum RemoteConsole {
    static func error(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    /// A status line on stdout, flushed at once so a log that pipes it sees it now.
    static let say: @Sendable (String) -> Void = { line in
        print(line)
        fflush(nil)
    }

    /// Status lines go to stderr with a time stamp, so stdout keeps only command output.
    static let log: @Sendable (String) -> Void = { line in
        error("[\(Date().formatted(.iso8601))] \(line)")
    }

    /// Asks on the terminal whether the phone shows the same code.
    static let confirmPairing: @Sendable (String, PairedMobileDevice) async -> Bool = { sas, device in
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                FileHandle.standardOutput.write(Data("Does \(device.name) show \(sas)? Type yes to pair: ".utf8))
                continuation.resume(returning: readLine()?.lowercased().hasPrefix("y") == true)
            }
        }
    }

    /// Returns at the first SIGINT or SIGTERM.
    static func waitForTermination() async {
        let (signals, sink) = AsyncStream<Int32>.makeStream()
        let sources = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { sink.yield(number) }
            source.resume()
            return source
        }
        for await _ in signals { break }
        sources.forEach { $0.cancel() }
    }
}
