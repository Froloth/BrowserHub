import ABRemote
import AVFoundation
import SwiftUI

struct RemoteCanvasView: View {
    @Bindable var model: BrowserModel
    @State private var editing = false
    @State private var password = false
    @State private var text = ""
    @State private var showTabs = false
    @State private var showURL = false
    @State private var address = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                tool("뒤로", "chevron.left") { model.send(.navigate(.back)) }
                tool("앞으로", "chevron.right") { model.send(.navigate(.forward)) }
                tool("새로 고침", "arrow.clockwise") { model.send(.navigate(.reload)) }
                tool("탭 전환", "square.on.square") {
                    model.tabs = []
                    model.send(.listTabs)
                    showTabs = true
                }
                tool("주소 열기", "globe") { showURL = true }
                Spacer(minLength: 0)
                Button("제어권 반환", role: .destructive, action: model.handBack)
                    .buttonStyle(.borderedProminent).tint(.red).font(.subheadline.bold())
            }.padding(.horizontal, 4)
            if let error = model.error {
                Button { model.error = nil } label: {
                    Label(error, systemImage: "xmark.circle").font(.caption).foregroundStyle(.red)
                }
            }
            ZStack {
                Color.black
                if let image = model.image {
                    CanvasSurface(image: image, send: model.send)
                } else {
                    ProgressView("화면을 불러오는 중…").tint(.white).foregroundStyle(.white)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if editing { input }
            HStack {
                tool("텍스트 입력", editing ? "keyboard.chevron.compact.down" : "keyboard") {
                    editing.toggle()
                    focused = editing
                    if !editing { text = "" }
                }
                Spacer()
                Text(model.session ?? "").font(.caption).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                tool("위로 스크롤", "arrow.up") { scroll(-400) }
                tool("아래로 스크롤", "arrow.down") { scroll(400) }
            }.padding(.horizontal)
        }
        .sheet(isPresented: $showTabs) {
            NavigationStack {
                List(model.tabs) { tab in
                    Button {
                        model.send(.switchTab(tab.id))
                        showTabs = false
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(tab.title)
                                Text(tab.url).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                            }
                            if tab.active { Spacer(); Image(systemName: "checkmark") }
                        }
                    }
                }
                .navigationTitle("탭 전환")
                .toolbar { Button("닫기") { showTabs = false } }
            }.privacyShield()
        }
        .sheet(isPresented: $showURL, onDismiss: { address = "" }) {
            NavigationStack {
                Form {
                    TextField("https://", text: $address).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit(openAddress)
                    Button("Mac에서 열기", action: openAddress).disabled(validURL == nil)
                }
                .navigationTitle("주소 열기")
                .toolbar { Button("취소") { showURL = false } }
            }.presentationDetents([.medium]).privacyShield()
        }
    }

    private func tool(_ label: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 44, height: 44) }
            .accessibilityLabel(Text(label))
    }

    private var validURL: URL? {
        let input = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: input.contains("://") ? input : "https://" + input),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private func openAddress() {
        guard let validURL else { return }
        model.send(.openURL(validURL.absoluteString))
        showURL = false
    }

    private func scroll(_ delta: Double) {
        if let center = NormalizedPoint(u: 0.5, v: 0.5) { model.send(.scroll(center, deltaY: delta)) }
    }

    private var input: some View {
        VStack {
            HStack {
                tool("비밀번호 입력 전환", password ? "lock.fill" : "lock.open") {
                    password.toggle()
                    focused = true
                }
                Group {
                    if password { SecureField("비밀번호", text: $text) }
                    else { TextField("텍스트 입력", text: $text) }
                }
                .textFieldStyle(.roundedBorder).focused($focused)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.send).onSubmit(submit)
                Button("전송", action: submit).disabled(text.isEmpty)
            }
            HStack {
                ForEach(["Enter", "Backspace", "Tab", "Esc"], id: \.self) { key in
                    Button(key) { model.send(.key(key == "Esc" ? "Escape" : key)) }
                }
            }.buttonStyle(.bordered)
        }.padding(.horizontal)
    }

    private func submit() {
        guard !text.isEmpty else { return }
        model.send(.insertText(text))
        text = ""
    }
}

private struct CanvasSurface: UIViewRepresentable {
    let image: UIImage
    let send: (RemoteClientMessage) -> Void

    func makeUIView(context: Context) -> TouchSurface {
        let view = TouchSurface()
        view.contentMode = .scaleAspectFit
        view.isUserInteractionEnabled = true
        view.send = send
        return view
    }

    func updateUIView(_ view: TouchSurface, context: Context) { view.image = image }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TouchSurface, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
    static func dismantleUIView(_ view: TouchSurface, coordinator: ()) { view.cancelDrag() }
}

private final class TouchSurface: UIImageView {
    var send: ((RemoteClientMessage) -> Void)?
    private var origin: CGPoint?
    private var last: NormalizedPoint?
    private var lastMove: TimeInterval = 0
    private var rendered = CGRect.zero

    private func normalized(_ point: CGPoint) -> NormalizedPoint? {
        NormalizedPoint(u: (point.x - rendered.minX) / rendered.width,
                        v: (point.y - rendered.minY) / rendered.height)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let size = image?.size, let location = touches.first?.location(in: self) else { return }
        rendered = AVMakeRect(aspectRatio: size, insideRect: bounds)
        if rendered.contains(location) { origin = location }
    }

    private func update(_ touch: UITouch) {
        let location = touch.location(in: self)
        guard let origin, let start = normalized(origin), let point = normalized(location) else { return }
        if last == nil {
            guard hypot(location.x - origin.x, location.y - origin.y) >= 6 else { return }
            send?(.pointerDown(start))
            lastMove = 0
        }
        last = point
        if touch.timestamp - lastMove >= 0.04 {
            send?(.pointerMove(point))
            lastMove = touch.timestamp
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first { update(touch) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = touches.first { update(touch) }
        if last == nil, let origin, let point = normalized(origin) { send?(.tap(point, count: 1)) }
        cancelDrag()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancelDrag() }

    func cancelDrag() {
        if let last { send?(.pointerUp(last)) }
        origin = nil
        last = nil
    }
}
