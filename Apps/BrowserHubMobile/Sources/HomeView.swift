import ABRemote
import SafariServices
import SwiftUI

struct HomeView: View {
    let model: BrowserModel
    @State private var resetting = false
    @State private var switchingAccount = false

    var body: some View {
        Group {
            if model.controlling {
                RemoteCanvasView(model: model)
            } else {
                NavigationStack {
                    List {
                        Section {
                            HStack {
                                SwiftailStatusCard(manager: model.tailnet)
                                Spacer(minLength: 0)
                                Menu("Swiftail 설정", systemImage: "ellipsis.circle") {
                                    Button("Tailnet 계정 변경") { switchingAccount = true }
                                }
                                .labelStyle(.iconOnly)
                                .confirmationDialog("Mac 연결을 종료하고 이 기기의 Swiftail 로그인 정보를 삭제할까요?",
                                                    isPresented: $switchingAccount, titleVisibility: .visible) {
                                    Button("Tailnet 계정 변경", role: .destructive) {
                                        Task { await model.switchTailnetAccount() }
                                    }
                                }
                            }
                        }
                        if let host = model.host { mac(host) }
                        else { onboarding }
                        if let error = model.error {
                            Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                        }
                        remoteSudo
                        if model.host != nil {
                            sessions
                            Section {
                                Button("새로 페어링", systemImage: "link.badge.plus") { model.openPairing() }
                                Button("기기 초기화", systemImage: "trash", role: .destructive) { resetting = true }
                            }
                        }
                    }
                    .disabled(model.authenticating)
                    .navigationTitle("BrowserHub")
                    .toolbar {
                        if model.host != nil {
                            Button("새로 고침", systemImage: "arrow.clockwise") {
                                if model.connected { model.send(.listHandoffs) }
                                else { model.reconnect() }
                            }.disabled(model.connecting || model.session != nil)
                        }
                    }
                    .confirmationDialog("이 기기의 키와 Mac 페어링 정보를 삭제할까요?", isPresented: $resetting,
                                        titleVisibility: .visible) {
                        Button("기기 초기화", role: .destructive, action: model.reset)
                    }
                }
            }
        }
        .sheet(isPresented: .constant(model.session != nil && !model.controlling && !model.authenticating)) {
            approval.interactiveDismissDisabled().privacyShield()
        }
    }

    private var onboarding: some View {
        Section {
            VStack(spacing: 20) {
                Image(systemName: "macbook.and.iphone").font(.system(size: 64)).foregroundStyle(.tint)
                Text("Mac과 연결하기").font(.title2.bold())
                Text("Mac에서 BrowserHub의 페어링 QR 코드를 열고 이 기기로 스캔하세요.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button { model.openPairing(scan: true) } label: {
                    Label("QR 코드 스캔", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                Button("페어링 링크 붙여넣기", systemImage: "doc.on.clipboard") {
                    model.openPairing()
                }.buttonStyle(.borderless)
            }.padding(.vertical)
        }
    }

    private func mac(_ host: PairedMacHost) -> some View {
        Section {
            HStack {
                Image(systemName: "desktopcomputer").font(.title).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text(host.macName).font(.headline)
                    Text(model.address).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                Badge(text: model.connected ? "연결됨" : model.connecting ? "연결 중" : "연결 끊김",
                      color: model.connected ? .green : .secondary)
            }
            if !model.connected && !model.connecting {
                Button("다시 연결", action: model.reconnect)
            }
        }
    }

    private var remoteSudo: some View {
        Section {
            HStack {
                Label("RemoteSudo", systemImage: "checkmark.shield").font(.headline)
                Spacer()
                Badge(text: model.hasRemoteSudo ? "사용 가능" : "설치 확인 필요",
                      color: model.hasRemoteSudo ? .green : .secondary)
            }
            if model.host != nil {
                Button("RemoteSudo 앱 열기", systemImage: "arrow.up.forward.app") {
                    UIApplication.shared.open(model.remoteSudoURL)
                }.disabled(!model.hasRemoteSudo)
            }
        } footer: { Text("Mac에서 승인을 요청하면 RemoteSudo에서 확인하세요.") }
    }

    private var sessions: some View {
        Section("브라우저 세션") {
            if model.sessions.isEmpty {
                Text(model.connected ? "제어할 세션이 없습니다." : "Mac에 연결하면 세션이 표시됩니다.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.sessions) { item in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(item.session).font(.headline)
                        Spacer()
                        Badge(text: item.state, color: .blue)
                    }
                    Text(item.title).lineLimit(2)
                    HStack {
                        Label("탭 \(item.tabCount)개", systemImage: "square.on.square")
                        if let gate = item.gateKind { Badge(text: gate, color: .orange) }
                    }.font(.subheadline).foregroundStyle(.secondary)
                    Button("원격 제어 시작", systemImage: "hand.tap") {
                        model.takeControl(item.session)
                    }.buttonStyle(.borderedProminent).disabled(model.session != nil)
                }.padding(.vertical, 6)
            }
        }
    }

    private var approval: some View {
        VStack(spacing: 20) {
            ProgressView()
            if let request = model.approval {
                Text("RemoteSudo 승인 대기 중...").font(.headline)
                Text(request.summary)
                Text(request.expires, style: .timer).monospacedDigit()
                    .task(id: request.expires) {
                        let remaining = max(0, request.expires.timeIntervalSinceNow)
                        try? await Task.sleep(for: .seconds(remaining))
                        guard !Task.isCancelled, model.approval?.expires == request.expires else { return }
                        model.handBack()
                        model.error = "RemoteSudo 승인 시간이 지났습니다. 다시 요청하세요."
                    }
                Button("RemoteSudo에서 승인하기", systemImage: "arrow.up.forward.app", action: model.openApproval)
                    .buttonStyle(.borderedProminent).disabled(!model.hasRemoteSudo)
                if !model.hasRemoteSudo { Text("RemoteSudo 설치를 확인하세요.") }
            } else {
                Text("제어 권한을 요청하고 있습니다.")
            }
            Button("취소", role: .cancel, action: model.handBack)
        }
        .padding()
        .presentationDetents([.medium, .large])
    }
}

struct Badge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text).font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 5).background(color.opacity(0.12), in: Capsule())
    }
}

struct SwiftailStatusCard: View {
    let manager: SwiftailNodeManager
    @State private var loggingIn = false

    var body: some View {
        switch manager.state {
        case .stopped:
            Button("Swiftail 연결") { manager.start() }
        case .starting:
            HStack {
                ProgressView()
                Text("Swiftail 네트워크 연결 중...")
            }
        case .needsLogin(let url):
            Button { loggingIn = true } label: {
                Label("Tailnet 로그인", systemImage: "network").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .sheet(isPresented: $loggingIn) { TailnetLogin(url: url).privacyShield() }
        case .needsMachineAuth:
            Label("Tailscale 관리 콘솔에서 기기 승인이 필요합니다.", systemImage: "clock")
        case let .running(fqdn, addresses, peerCount):
            if manager.isLockedOut {
                VStack(alignment: .leading, spacing: 6) {
                    Badge(text: "Tailnet Lock 서명 필요 · \(fqdn ?? addresses.first ?? "Tailnet")", color: .orange)
                    if let key = manager.lockedOutNodeKey {
                        Text(key).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            .truncationMode(.middle)
                        Button("노드 키 복사", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = key
                        }.font(.caption).buttonStyle(.bordered)
                    }
                }
            } else {
                Badge(text: "Swiftail 연결됨 · \(fqdn ?? addresses.first ?? "Tailnet") (피어 \(peerCount))",
                      color: .green)
            }
        case .failed(let message):
            VStack(alignment: .leading) {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                Button("다시 연결") { manager.start() }.buttonStyle(.bordered)
            }
        }
    }
}

private struct TailnetLogin: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
