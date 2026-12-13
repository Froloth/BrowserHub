import ABRemote
import SwiftUI

struct RemoteCanvasView: View {
    @Bindable var model: BrowserModel
    @State private var editing = false
    @State private var kind = InputKind.text
    @State private var text = ""
    @State private var showTabs = false
    @State private var showURL = false
    @State private var address = ""
    @State private var zoomScale = 1.0
    @State private var zoomRequest = ZoomRequest()
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                tool("뒤로", "chevron.left") { model.send(.navigate(.back)) }
                tool("앞으로", "chevron.right") { model.send(.navigate(.forward)) }
                tool("새로 고침", "arrow.clockwise") { model.send(.navigate(.reload)) }
                tool(model.liveTabCount > 1 ? "탭 전환, \(model.liveTabCount)개" : "탭 전환", "square.on.square") {
                    model.tabs = []
                    model.send(.listTabs)
                    showTabs = true
                }
                .overlay(alignment: .topTrailing) {
                    if model.liveTabCount > 1 {
                        Text("\(model.liveTabCount)").font(.caption2.bold()).monospacedDigit()
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.tint, in: Capsule()).foregroundStyle(.white)
                            .offset(x: -2, y: 4).allowsHitTesting(false)
                    }
                }
                tool("주소 열기", "globe") { showURL = true }
                Spacer(minLength: 0)
                Button("제어권 반환", role: .destructive, action: model.handBack)
                    .buttonStyle(.borderedProminent).tint(.red).font(.subheadline.bold())
            }.padding(.horizontal, 4)
            statusBar
            if let error = model.error {
                Button { model.error = nil } label: {
                    Label(error, systemImage: "xmark.circle").font(.caption).foregroundStyle(.red)
                }
            }
            ZStack {
                Color.black
                CanvasSurface(image: model.image, zoom: zoomRequest, send: model.send) { zoomScale = $0 }
                if model.image == nil {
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
                Button(action: toggleZoom) {
                    Label(zoomScale > 1.01 ? String(format: "%.1f×", zoomScale) : "1×",
                          systemImage: zoomScale > 1.01 ? "minus.magnifyingglass" : "plus.magnifyingglass")
                        .font(.subheadline.monospacedDigit()).frame(minHeight: 44)
                }
                .disabled(model.image == nil)
                .accessibilityLabel(Text(zoomScale > 1.01 ? "원래 크기로" : "2.5배 확대"))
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

    private var statusBar: some View {
        HStack(spacing: 8) {
            Text(URL(string: model.pageURL)?.host() ?? (model.pageTitle.isEmpty ? model.session ?? "" : model.pageTitle))
                .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if model.liveGateKind == "captcha" {
                badge("보안 확인 필요")
            } else if model.liveGateKind == "auth" {
                badge("로그인 필요")
            } else if model.gateCleared {
                Button("인증 통과됨 · 제어권 반환", systemImage: "checkmark.seal.fill", action: model.handBack)
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.small)
                    .tint(.green).font(.caption.bold())
            }
        }
        .frame(minHeight: 28).padding(.horizontal, 12).padding(.bottom, 4)
    }

    private func badge(_ title: String) -> some View {
        Text(title).font(.caption.bold()).foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.orange, in: Capsule())
    }

    private func tool(_ label: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).frame(width: 44, height: 44) }
            .accessibilityLabel(Text(label))
    }

    private func toggleZoom() {
        let target = zoomScale > 1.01 ? 1.0 : 2.5
        zoomScale = target
        zoomRequest = ZoomRequest(id: zoomRequest.id + 1, scale: target)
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
            Picker("입력 종류", selection: $kind) {
                ForEach(InputKind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: kind) { focused = true }
            HStack {
                field
                    .textFieldStyle(.roundedBorder).focused($focused)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.send).onSubmit { submit() }
                Button("전송") { submit() }.disabled(text.isEmpty)
                Button("전송+↵") { submit(enter: true) }.disabled(text.isEmpty).font(.subheadline)
            }
            HStack {
                ForEach(["Enter", "Tab", "Backspace", "Esc"], id: \.self) { key in
                    Button(key) { model.send(.key(key == "Esc" ? "Escape" : key)) }
                }
            }.buttonStyle(.bordered)
        }.padding(.horizontal)
    }

    @ViewBuilder private var field: some View {
        switch kind {
        case .text:
            TextField("텍스트", text: $text)
        case .username:
            TextField("아이디", text: $text).textContentType(.username).keyboardType(.emailAddress)
        case .password:
            SecureField("비밀번호", text: $text).textContentType(.password)
        case .oneTimeCode:
            TextField("인증번호", text: $text).textContentType(.oneTimeCode).keyboardType(.numberPad)
        }
    }

    private func submit(enter: Bool = false) {
        guard !text.isEmpty else { return }
        model.send(.insertText(text))
        if enter { model.send(.key("Enter")) }
        text = ""
    }
}

private enum InputKind: CaseIterable, Identifiable {
    case text, username, password, oneTimeCode

    var id: Self { self }
    var title: String {
        switch self {
        case .text: "텍스트"
        case .username: "아이디"
        case .password: "비밀번호"
        case .oneTimeCode: "인증번호"
        }
    }
}

private struct ZoomRequest: Equatable {
    var id = 0
    var scale = 1.0
}

private struct CanvasSurface: UIViewRepresentable {
    let image: UIImage?
    let zoom: ZoomRequest
    let send: (RemoteClientMessage) -> Void
    let onScaleChange: (Double) -> Void

    func makeUIView(context: Context) -> TouchSurface { TouchSurface() }

    func updateUIView(_ view: TouchSurface, context: Context) {
        view.send = send
        view.onScaleChange = onScaleChange
        if view.currentImage !== image { view.currentImage = image }
        if view.appliedZoomID != zoom.id {
            view.appliedZoomID = zoom.id
            view.zoom(to: zoom.scale)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TouchSurface, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleUIView(_ view: TouchSurface, coordinator: ()) { view.cancelDrag() }
}

/// Renders the remote frame with local zoom and pan. One finger taps or drags on the page;
/// two fingers pinch or pan the local view only and never reach the page.
private final class TouchSurface: UIView, UIGestureRecognizerDelegate {
    var send: ((RemoteClientMessage) -> Void)?
    var onScaleChange: ((Double) -> Void)?
    var appliedZoomID = 0
    var currentImage: UIImage? {
        didSet {
            imageView.image = currentImage
            updateLayout()
        }
    }
    /// Named `canvasTransform` because `UIView.transform` already exists.
    private(set) var canvasTransform = RemoteCanvasTransform.identity {
        didSet { updateLayout() }
    }

    private let imageView = UIImageView()
    private let ring = TouchSurface.makeRing()
    private var origin: CGPoint?
    private var dragging = false
    private var lastSentPoint: NormalizedPoint?
    private var lastMove: TimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isMultipleTouchEnabled = true
        imageView.contentMode = .scaleToFill
        ring.isHidden = true
        addSubview(imageView)
        addSubview(ring)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        for gesture in [pinch, pan] as [UIGestureRecognizer] {
            gesture.cancelsTouchesInView = false
            gesture.delaysTouchesEnded = false
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("TouchSurface is created in code only") }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateLayout()
    }

    func zoom(to scale: Double) {
        guard let size = currentImage?.size else { return }
        canvasTransform = canvasTransform.centered(scale: scale, viewWidth: bounds.width, viewHeight: bounds.height,
                                                   imageWidth: size.width, imageHeight: size.height)
    }

    private func updateLayout() {
        guard let size = currentImage?.size,
              let rect = canvasTransform.contentRect(viewWidth: bounds.width, viewHeight: bounds.height,
                                                     imageWidth: size.width, imageHeight: size.height)
        else { return }
        imageView.frame = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }

    private func normalized(_ point: CGPoint) -> NormalizedPoint? {
        guard let size = currentImage?.size else { return nil }
        return canvasTransform.normalizedPoint(viewX: point.x, viewY: point.y,
                                               viewWidth: bounds.width, viewHeight: bounds.height,
                                               imageWidth: size.width, imageHeight: size.height)
    }

    // MARK: Two-finger zoom and pan

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer.view === self && other.view === self
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        if gesture.state == .began { cancelDrag() }
        guard [.began, .changed].contains(gesture.state), let size = currentImage?.size else { return }
        let anchor = gesture.location(in: self)
        let previous = canvasTransform.scale
        canvasTransform = canvasTransform.zoomed(by: Double(gesture.scale), anchorX: anchor.x, anchorY: anchor.y,
                                                 viewWidth: bounds.width, viewHeight: bounds.height,
                                                 imageWidth: size.width, imageHeight: size.height)
        gesture.scale = 1
        if canvasTransform.scale != previous { onScaleChange?(canvasTransform.scale) }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { cancelDrag() }
        guard [.began, .changed].contains(gesture.state), let size = currentImage?.size else { return }
        let delta = gesture.translation(in: self)
        canvasTransform = canvasTransform.panned(deltaX: delta.x, deltaY: delta.y,
                                                 viewWidth: bounds.width, viewHeight: bounds.height,
                                                 imageWidth: size.width, imageHeight: size.height)
        gesture.setTranslation(.zero, in: self)
    }

    // MARK: One-finger tap and drag

    private func fingerCount(_ event: UIEvent?) -> Int { event?.touches(for: self)?.count ?? 1 }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard touches.count == 1, fingerCount(event) == 1, let touch = touches.first else {
            cancelDrag()
            return
        }
        let location = touch.location(in: self)
        guard bounds.contains(location), normalized(location) != nil else { return }
        origin = location
        dragging = false
        lastSentPoint = nil
        ring.center = location
        ring.isHidden = false
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard fingerCount(event) == 1 else {
            cancelDrag()
            return
        }
        guard let origin, let touch = touches.first else { return }
        let location = touch.location(in: self)
        ring.center = location
        if !dragging {
            guard hypot(location.x - origin.x, location.y - origin.y) >= 3, let start = normalized(origin) else { return }
            dragging = true
            lastSentPoint = start
            send?(.pointerDown(start))
            lastMove = 0
        }
        if let point = normalized(location), touch.timestamp - lastMove >= 0.016 {
            send?(.pointerMove(point))
            lastSentPoint = point
            lastMove = touch.timestamp
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if dragging {
            let location = touches.first.map { $0.location(in: self) }
            if let point = location.flatMap(normalized) ?? lastSentPoint {
                if point != lastSentPoint { send?(.pointerMove(point)) }
                send?(.pointerUp(point))
            }
        } else if let origin, let tapPoint = normalized(origin) {
            send?(.tap(tapPoint, count: 1))
            ripple(at: origin)
        }
        resetTouch()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancelDrag() }

    /// Ends a started drag with `pointerUp` at the last sent point and drops any pending tap.
    func cancelDrag() {
        if dragging, let lastSentPoint { send?(.pointerUp(lastSentPoint)) }
        resetTouch()
    }

    private func resetTouch() {
        origin = nil
        dragging = false
        lastSentPoint = nil
        ring.isHidden = true
    }

    // MARK: Local touch indicators (drawn on the phone only)

    private static func makeRing(diameter: CGFloat = 36) -> UIView {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        view.layer.cornerRadius = diameter / 2
        view.layer.borderWidth = 2
        view.layer.borderColor = UIColor.systemBlue.withAlphaComponent(0.8).cgColor
        view.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.15)
        view.isUserInteractionEnabled = false
        return view
    }

    private func ripple(at point: CGPoint) {
        let ripple = Self.makeRing()
        ripple.center = point
        addSubview(ripple)
        UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            ripple.alpha = 0
            ripple.transform = CGAffineTransform(scaleX: 1.6, y: 1.6)
        } completion: { _ in
            ripple.removeFromSuperview()
        }
    }
}
