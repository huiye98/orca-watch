import AVFoundation
import SwiftUI

struct PairHostSheet: View {
    @Environment(\.dismiss) private var dismiss
    let coordinator: CompanionCoordinator

    @State private var mode: PairInputMode = .camera
    @State private var pastedCode = ""
    @State private var scanError: String?

    enum PairInputMode: String, CaseIterable, Identifiable {
        case camera = "扫码配对"
        case paste = "粘贴链接"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Picker("配对方式", selection: $mode) {
                    ForEach(PairInputMode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if mode == .camera {
                    cameraSection
                } else {
                    pasteSection
                }

                if let err = scanError ?? coordinator.lastErrorMessage {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                if coordinator.isPairing {
                    ProgressView("正在与 Mac Orca 建立 E2EE 加密连接…")
                        .padding(.vertical, 6)
                }

                Spacer(minLength: 0)
            }
            .padding(.top, 12)
            .navigationTitle("绑定 Mac Orca")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private var cameraSection: some View {
        VStack(spacing: 14) {
            ZStack {
                QRCameraPreviewView { code in
                    guard !coordinator.isPairing else { return }
                    Task {
                        scanError = nil
                        let ok = await coordinator.pair(rawCode: code)
                        if ok { dismiss() }
                    }
                } onCameraUnavailable: { message in
                    scanError = message
                }
                .clipShape(RoundedRectangle(cornerRadius: 18))

                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(.white.opacity(0.85), lineWidth: 2)
                    .frame(width: 210, height: 210)
            }
            .frame(height: 310)
            .padding(.horizontal)

            VStack(alignment: .leading, spacing: 6) {
                Text("在 Mac 端打开配对二维码：")
                    .font(.subheadline.weight(.semibold))
                Text("1. 打开 Mac 上的 Orca → Settings → Mobile")
                Text("2. 或在终端执行 orca pair --mobile")
                Text("3. 扫描二维码即可与官方 App 共存，不影响现有绑定")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
        }
    }

    private var pasteSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("粘贴 orca://pair?code=... 链接")
                .font(.subheadline.weight(.semibold))

            TextEditor(text: $pastedCode)
                .font(.system(.footnote, design: .monospaced))
                .frame(height: 120)
                .padding(8)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))

            HStack {
                Button("从剪贴板粘贴") {
                    if let text = UIPasteboard.general.string {
                        pastedCode = text
                    }
                }
                .buttonStyle(.bordered)

                Spacer()

                Button("立即连接") {
                    Task {
                        scanError = nil
                        let ok = await coordinator.pair(rawCode: pastedCode)
                        if ok { dismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(pastedCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || coordinator.isPairing)
            }
        }
        .padding(.horizontal)
    }
}

/// Lightweight AVFoundation QR scanner view.
struct QRCameraPreviewView: UIViewControllerRepresentable {
    let onCodeScanned: (String) -> Void
    let onCameraUnavailable: (String) -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let vc = QRScannerViewController()
        vc.onCodeScanned = onCodeScanned
        vc.onCameraUnavailable = onCameraUnavailable
        return vc
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCodeScanned: ((String) -> Void)?
    var onCameraUnavailable: ((String) -> Void)?

    private let captureSession = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var hasEmitted = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureCamera()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hasEmitted = false
        startRunningIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if captureSession.isRunning {
            let box = CaptureSessionBox(captureSession)
            DispatchQueue.global(qos: .userInitiated).async {
                box.session.stopRunning()
            }
        }
    }

    private func configureCamera() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              captureSession.canAddInput(input) else {
            onCameraUnavailable?("当前设备无可用相机（如模拟器），请切换上方「粘贴链接」配对。")
            return
        }
        captureSession.addInput(input)

        let output = AVCaptureMetadataOutput()
        guard captureSession.canAddOutput(output) else {
            onCameraUnavailable?("无法初始化二维码扫描器。")
            return
        }
        captureSession.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]

        let preview = AVCaptureVideoPreviewLayer(session: captureSession)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        previewLayer = preview
        startRunningIfNeeded()
    }

    private func startRunningIfNeeded() {
        guard previewLayer != nil, !captureSession.isRunning else { return }
        let box = CaptureSessionBox(captureSession)
        DispatchQueue.global(qos: .userInitiated).async {
            box.session.startRunning()
        }
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let value = readable.stringValue,
              !value.isEmpty else {
            return
        }
        Task { @MainActor in
            guard !self.hasEmitted else { return }
            self.hasEmitted = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            self.onCodeScanned?(value)
        }
    }
}

private final class CaptureSessionBox: @unchecked Sendable {
    let session: AVCaptureSession
    init(_ session: AVCaptureSession) { self.session = session }
}
