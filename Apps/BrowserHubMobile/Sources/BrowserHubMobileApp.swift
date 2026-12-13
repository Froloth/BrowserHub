import ABRemote
import SwiftUI

@main
struct BrowserHubMobileApp: App {
    @State private var model = BrowserModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            HomeView(model: model)
                .sheet(isPresented: $model.pairing, onDismiss: model.finishPairing) {
                    PairingView(model: model)
                        .interactiveDismissDisabled()
                        .privacyShield()
                }
                .task { model.tailnet.start() }
                .onChange(of: model.tailnet.isRunning) {
                    if model.tailnet.isRunning && !model.pairing && !model.connected && model.host != nil {
                        model.reconnect()
                    }
                }
                .onOpenURL { model.openPairing(link: $0) }
                .onChange(of: phase, initial: true) {
                    if phase == .active { model.activate() }
                }
                .privacyShield()
        }
    }
}

extension View {
    func privacyShield() -> some View {
        modifier(PrivacyShield())
    }
}

private struct PrivacyShield: ViewModifier {
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.overlay {
            if phase != .active {
                Color(uiColor: .systemBackground).ignoresSafeArea()
                    .overlay { Image(systemName: "lock.fill").font(.largeTitle) }
            }
        }
    }
}

@MainActor @Observable
final class BrowserModel {
    var host: PairedMacHost?
    var connecting = false
    var connected = false
    var sessions: [HandoffSummary] = []
    var hasRemoteSudo = false
    var error: String?
    var pairing = false
    var scan = false
    var offer: RemotePairingOffer?
    var sas: String?
    var pairingBusy = false
    private(set) var session: String?
    private(set) var authenticating = false
    var approval: (summary: String, expires: Date)?
    var controlling = false
    var image: UIImage?
    var tabs: [TabSummary] = []
    var pageURL = ""
    var pageTitle = ""
    var liveGateKind: String?
    var liveGateMarker: String?
    var liveTabCount = 1
    var hadGateInControl = false
    var gateCleared = false
    var remoteSudoURL: URL { URL(string: "remote-sudo://approvals")! }
    var address: String { connected ? client.address : host?.hosts.first ?? "" }

    let tailnet = SwiftailNodeManager()
    private var client: RemoteBridgeClient

    private var operation: Task<Void, Never>?
    private var authorization: Task<Void, Never>?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    init() {
        client = RemoteBridgeClient(tailnet: tailnet)
    }

    func switchTailnetAccount() async {
        stop()
        error = nil
        await tailnet.resetIdentity()
        if case .stopped = tailnet.state { tailnet.start() }
    }

    func openApproval() {
        guard approval != nil else { return }
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "RemoteSudo approval") { [weak self] in
            self?.endBackgroundTask()
        }
        UIApplication.shared.open(remoteSudoURL) { [weak self] opened in
            if !opened { self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    func activate() {
        endBackgroundTask()
        hasRemoteSudo = UIApplication.shared.canOpenURL(remoteSudoURL)
        if pairing { return }
        if connected && session == nil { send(.listHandoffs) }
        if !connected && !connecting { reconnect() }
    }

    private func stop() {
        operation?.cancel()
        operation = nil
        client.close()
        client = RemoteBridgeClient(tailnet: tailnet)
        connecting = false
        connected = false
        sessions = []
        clearControl()
        pairingBusy = false
        sas = nil
    }

    func reset() {
        stop()
        do {
            try PairedHostStore.reset()
            host = nil
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func openPairing(link: URL? = nil, scan: Bool = false) {
        guard session == nil, !pairing else { return }
        stop()
        self.scan = scan
        pairing = true
        error = nil
        if let link { parse(link.absoluteString) }
    }

    func parse(_ text: String) {
        scan = false
        error = nil
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let offer = try? RemotePairingOffer(deepLinkURL: url) else {
            error = BridgeError.invalidLink.localizedDescription
            return
        }
        guard !offer.isExpired() else {
            error = BridgeError.expired.localizedDescription
            return
        }
        self.offer = offer
    }

    func pair() {
        guard let offer, !pairingBusy else { return }
        pairingBusy = true
        error = nil
        operation = Task { [client] in
            do {
                if sas == nil {
                    let code = try await client.startPairing(offer: offer)
                    try Task.checkCancellation()
                    sas = code
                } else {
                    let paired = try await client.confirmPairing()
                    try Task.checkCancellation()
                    host = paired
                    pairing = false
                }
                pairingBusy = false
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    func cancelPairing() {
        stop()
        pairing = false
    }

    func finishPairing() {
        offer = nil
        scan = false
        reconnect()
    }

    func reconnect() {
        stop()
        error = nil
        do { host = try PairedHostStore.load() }
        catch { self.error = error.localizedDescription; return }
        guard let host else { return }
        connecting = true
        operation = Task { [client] in
            do {
                try await client.connect(host: host)
                let timer = Task {
                    do {
                        while !Task.isCancelled {
                            try await Task.sleep(for: .seconds(10))
                            try client.send(.heartbeat)
                            if session == nil { try client.send(.listHandoffs) }
                        }
                    } catch {
                        if !Task.isCancelled { fail(error) }
                    }
                }
                defer { timer.cancel() }
                while !Task.isCancelled {
                    let message = try await client.receive()
                    try Task.checkCancellation()
                    handle(message)
                }
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    private func fail(_ failure: Error) {
        stop()
        error = failure is RemoteCryptoError ? "Mac 인증에 실패했습니다. 페어링 정보를 확인하세요." : failure.localizedDescription
    }

    func send(_ message: RemoteClientMessage) {
        guard connected else { return }
        do { try client.send(message) }
        catch { fail(error) }
    }

    func takeControl(_ name: String) {
        guard connected, session == nil else { return }
        error = nil
        authenticating = true
        session = name
        let matching = sessions.first { $0.session == name }
        liveGateKind = matching?.gateKind
        hadGateInControl = matching?.gateKind != nil
        gateCleared = false
        pageTitle = matching?.title ?? ""
        liveTabCount = max(matching?.tabCount ?? 1, 1)
        authorization = Task {
            do {
                try await authenticateUser(reason: "\(name) 세션을 원격 제어합니다.")
                authenticating = false
                send(.takeControl(session: name))
            } catch {
                guard !Task.isCancelled else { return }
                clearControl()
                self.error = error.localizedDescription
            }
        }
    }

    func handBack() {
        if let session, !authenticating { send(.handBack(session: session)) }
        clearControl()
        send(.listHandoffs)
    }

    private func clearControl() {
        endBackgroundTask()
        authorization?.cancel()
        authorization = nil
        authenticating = false
        session = nil
        approval = nil
        controlling = false
        image = nil
        tabs = []
        pageURL = ""
        pageTitle = ""
        liveGateKind = nil
        liveGateMarker = nil
        liveTabCount = 1
        hadGateInControl = false
        gateCleared = false
    }

    private func handle(_ message: RemoteServerMessage) {
        switch message {
        case .welcome, .handoffs:
            connecting = false
            connected = true
            if case let .handoffs(items) = message { sessions = items }
        case let .approvalPending(name, summary, expires) where name == session && !authenticating:
            approval = (summary, expires)
        case let .controlState(name, phase, detail) where name == session && !authenticating:
            if phase == "controlling" {
                endBackgroundTask()
                approval = nil
                controlling = true
            } else if !["pending", "approvalPending", "requesting"].contains(phase) {
                clearControl()
                error = detail
                send(.listHandoffs)
            }
        case let .frame(_, jpeg, _, _, _) where controlling:
            image = UIImage(data: jpeg)
        case let .tabs(items, active) where controlling:
            tabs = items.map { tab in
                var copy = tab
                if let active { copy.active = tab.id == active }
                return copy
            }
            liveTabCount = max(items.count, 1)
            if let tab = items.first(where: { $0.id == active }) {
                if pageURL.isEmpty { pageURL = tab.url }
                if pageTitle.isEmpty { pageTitle = tab.title }
            }
        case let .pageState(name, url, title, gateKind, gateMarker, tabCount) where name == session:
            pageURL = url
            pageTitle = title
            liveGateMarker = gateMarker
            liveTabCount = max(tabCount, 1)
            if gateKind != nil {
                hadGateInControl = true
                gateCleared = false
            } else if hadGateInControl && liveGateKind != nil {
                gateCleared = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
            liveGateKind = gateKind
        case let .error(_, code, message):
            if connecting { fail(BridgeError.rejected(code, message)); return }
            error = message
            if !controlling { clearControl() }
        default: break
        }
    }
}
