public import ABCore

/// Params of `session.connect`: attach a session to a browser started elsewhere.
///
/// The policy is carried as the same three flat keys `session.open` uses, because command parameters
/// are flat and typed (`CommandParameter.Kind` has no object kind).
public struct SessionConnectParams: Sendable, Equatable, Codable {
    public var session: SessionID
    /// `ws://127.0.0.1:<port>/devtools/browser/<id>`, `http://127.0.0.1:<port>`, or `127.0.0.1:<port>`.
    public var endpoint: String
    /// Hosts the session may open (`example.com` or `*.example.com`). Empty or nil allows every host.
    public var allowDomains: [String]?
    /// Hosts the session may never open. A deny rule wins over an allow rule.
    public var denyDomains: [String]?
    /// False blocks `eval` and `wait --fn`. Nil allows them.
    public var allowEval: Bool?

    public init(session: SessionID, endpoint: String, policy: PolicyConfig = .permissive) {
        self.session = session
        self.endpoint = endpoint
        self.allowDomains = policy.allowDomains.isEmpty ? nil : policy.allowDomains
        self.denyDomains = policy.denyDomains.isEmpty ? nil : policy.denyDomains
        self.allowEval = policy.allowEval ? nil : false
    }

    /// The policy these params ask for.
    public var policy: PolicyConfig {
        PolicyConfig(allowDomains: allowDomains ?? [], denyDomains: denyDomains ?? [], allowEval: allowEval ?? true)
    }
}

extension CommandCatalog {
    /// The descriptor of `session.connect`, taking the method as a parameter so it can be built before the
    /// method case exists. The session family of the ring in `CommandCatalog+Descriptors` returns it.
    public static func connectDescriptor(method: RPCMethod) -> CommandDescriptor {
        CommandDescriptor(
            method: method,
            summary: "Attach the session to a browser started elsewhere with --remote-debugging-port.",
            isMutating: true,
            parameters: [
                sessionParameter,
                CommandParameter(
                    "endpoint", .string,
                    summary: "DevTools endpoint on this machine: ws://127.0.0.1:<port>/devtools/browser/<id>, "
                        + "http://127.0.0.1:<port>, or 127.0.0.1:<port>."),
                CommandParameter(
                    "allowDomains", .stringList, isRequired: false,
                    summary: "Hosts the session may open (example.com or *.example.com); others are blocked."),
                CommandParameter(
                    "denyDomains", .stringList, isRequired: false,
                    summary: "Hosts the session may never open; deny rules win over allow rules."),
                CommandParameter(
                    "allowEval", .boolean, isRequired: false, summary: "False blocks eval and wait --fn page scripts.")
            ])
    }
}
