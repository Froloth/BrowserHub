@preconcurrency import AVFoundation
import SwiftUI

struct PairingView: View {
    @Bindable var model: BrowserModel
    @State private var link = ""

    var body: some View {
        NavigationStack {
            Form {
                if let offer = model.offer {
                    Section("페어링할 Mac") {
                        Label(offer.macName, systemImage: "desktopcomputer").font(.headline)
                        Text(offer.hosts.joined(separator: ", ")).font(.callout.monospaced())
                        if model.host != nil { Text("완료하면 기존 Mac 연결을 교체합니다.").foregroundStyle(.secondary) }
                    }
                    Section { SwiftailStatusCard(manager: model.tailnet) }
                    Section {
                        if let code = model.sas {
                            VStack(spacing: 14) {
                                Text("Mac에 표시된 숫자와 일치하는지 확인하세요.")
                                Text(code).font(.system(size: 42, weight: .bold, design: .monospaced))
                                    .tracking(6).minimumScaleFactor(0.6).lineLimit(1)
                                Text("숫자가 다르면 취소하세요.").foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity).padding(.vertical)
                        }
                        if model.pairingBusy {
                            ProgressView(model.sas == nil ? "Mac에 연결 중…" : "페어링 확인 중…")
                        } else {
                            Button(model.sas == nil ? "인증 코드 받기" : "코드 일치 · 본인 인증 후 페어링",
                                   systemImage: model.sas == nil ? "link" : "faceid", action: model.pair)
                        }
                    }
                } else {
                    Section { SwiftailStatusCard(manager: model.tailnet) }
                    if model.scan {
                        Section("Mac의 QR 코드를 화면 안에 맞추세요") {
                            QRScanner { value in
                                if let value { model.parse(value) }
                                else {
                                    model.scan = false
                                    model.error = "카메라를 사용할 수 없습니다. 설정에서 권한을 확인하거나 링크를 붙여넣으세요."
                                }
                            }.frame(height: 280).listRowInsets(EdgeInsets())
                        }
                    } else {
                        Button("QR 코드 스캔", systemImage: "qrcode.viewfinder") { model.scan = true }
                    }
                    Section("페어링 링크 붙여넣기") {
                        SecureField("browserhub://pair?…", text: $link)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .onSubmit(submit)
                        Button("링크 확인", action: submit).disabled(link.isEmpty)
                    }
                }
                if let error = model.error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("Mac 페어링")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소") { model.cancelPairing() }
                }
            }
        }
    }

    private func submit() {
        model.parse(link)
        link = ""
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    let result: (String?) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.result = result
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {}

    static func dismantleUIViewController(_ controller: ScannerController, coordinator: ()) {
        controller.stop()
    }
}

private final class ScannerController: UIViewController, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
    var result: ((String?) -> Void)?
    private let capture = AVCaptureSession()
    private let queue = DispatchQueue(label: "BrowserHubMobile.camera")
    private lazy var preview = AVCaptureVideoPreviewLayer(session: capture)

    override func viewDidLoad() {
        super.viewDidLoad()
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        Task {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard result != nil else { return }
            let output = AVCaptureMetadataOutput()
            guard granted, let camera = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: camera),
                  capture.canAddInput(input) else { result?(nil); return }
            capture.addInput(input)
            guard capture.canAddOutput(output) else { result?(nil); return }
            capture.addOutput(output)
            guard output.availableMetadataObjectTypes.contains(.qr) else { result?(nil); return }
            output.metadataObjectTypes = [.qr]
            output.setMetadataObjectsDelegate(self, queue: .main)
            queue.async { [capture] in capture.startRunning() }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview.frame = view.bounds
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let code = objects.first as? AVMetadataMachineReadableCodeObject,
              let value = code.stringValue else { return }
        result?(value)
        stop()
    }

    func stop() {
        result = nil
        queue.async { [capture] in capture.stopRunning() }
    }
}
