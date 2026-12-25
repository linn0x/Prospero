import AVFoundation
import Network
import ProsperoKit
import SwiftUI

/// Pairs with a computer: by its QR code, by the code as text, or by an address and a code.
struct PairSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var manual = !Scanner.hasCamera
  @State private var code = ""
  @State private var address = ""
  @State private var problem: String?
  @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)
  @State private var nearby: [String] = []

  var body: some View {
    NavigationStack {
      Group { if manual { typed } else { scanning } }
        .navigationTitle("配对电脑").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
          ToolbarItem(placement: .principal) {
            Picker("方式", selection: $manual) { Text("扫码").tag(false); Text("手动").tag(true) }.pickerStyle(.segmented).frame(width: 180)
          }
        }
    }
    .task { await look() }
  }

  private var scanning: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      switch camera {
      case .authorized:
        Scanner { found in pair(found, address: nil) }.ignoresSafeArea()
        RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.9), lineWidth: 3).frame(width: 240, height: 240)
        VStack {
          Spacer()
          Text(problem ?? "对准电脑上的配对二维码").font(.callout.weight(.medium)).padding(.horizontal, 16).padding(.vertical, 10).glassEffect(.regular, in: .capsule).padding(.bottom, 40)
        }
      case .notDetermined:
        ProgressView().tint(.white).task { camera = await AVCaptureDevice.requestAccess(for: .video) ? .authorized : .denied }
      default:
        VStack(spacing: 16) {
          Image(systemName: "camera.fill").font(.largeTitle)
          Text("没有相机权限").font(.headline)
          Text("可以在系统设置里允许 Prospero 使用相机，或改用手动输入配对码。").font(.callout).multilineTextAlignment(.center).opacity(0.8)
          Button("打开设置") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }.buttonStyle(.glassProminent)
          Button("手动输入配对码") { manual = true }.buttonStyle(.glass)
        }.foregroundStyle(.white).padding(32)
      }
    }
  }

  private var typed: some View {
    Form {
      Section {
        TextField("prospero://pair?d=…", text: $code, axis: .vertical).lineLimit(3...6).font(.callout.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
          .accessibilityLabel("配对码")
        Button("从剪贴板粘贴") { if let text = UIPasteboard.general.string { code = text.trimmingCharacters(in: .whitespacesAndNewlines) } }
      } header: { Text("配对码") } footer: { Text("在电脑上的 Prospero 打开“设备”，或在终端运行 prospero pair，复制以 prospero:// 开头的配对码。") }
      Section {
        TextField("192.168.1.5 或 192.168.1.5:4343", text: $address).keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never)
          .accessibilityLabel("电脑地址")
      } header: { Text("电脑地址（可选）") } footer: {
        Text(nearby.isEmpty ? "配对码里的地址连不上时，在这里填电脑的 IP。" : "在本地网络发现：" + nearby.joined(separator: "、"))
      }
      if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) } }
      Section {
        Button("配对") { pair(code, address: address) }.frame(maxWidth: .infinity).disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
  }

  private func pair(_ text: String, address: String?) {
    do {
      try model.pair(code: text, address: address)
      Haptics.success()
      model.say("已配对")
      dismiss()
    } catch {
      Haptics.warning()
      problem = Self.words(error)
    }
  }

  static func words(_ error: any Error) -> String {
    switch error {
    case RemoteHost.BadCode.notACode: "这不是 Prospero 的配对码。"
    case RemoteHost.BadCode.damaged: "配对码不完整或已损坏，请重新生成。"
    case RemoteHost.BadCode.newer: "配对码来自更新的版本，请先升级手机上的 Prospero。"
    case PairingProblem.wouldLoseRelay: "这台电脑目前只能通过中继连接；不含中继的配对码会让它连不上，已保留原来的配对。"
    case PairingProblem.badAddress: "地址写法不对，例如 192.168.1.5 或 192.168.1.5:4343。"
    default: Words.error(error)
    }
  }

  /// Computers that announce themselves nearby, as a hint only.
  private func look() async {
    let browser = NWBrowser(for: .bonjour(type: "_prospero._tcp", domain: nil), using: .tcp)
    let found = AsyncStream<[String]> { stream in
      browser.browseResultsChangedHandler = { results, _ in
        stream.yield(results.compactMap { if case .service(let name, _, _, _) = $0.endpoint { name } else { nil } })
      }
      stream.onTermination = { _ in browser.cancel() }
      browser.start(queue: .main)
    }
    let stop = Task { try? await Task.sleep(for: .seconds(8)); browser.cancel() }
    for await names in found { nearby = names; if stop.isCancelled { break } }
  }
}

/// The camera, reading QR codes. It tells of each code once.
private struct Scanner: UIViewRepresentable {
  static var hasCamera: Bool { AVCaptureDevice.default(for: .video) != nil }
  var found: (String) -> Void

  func makeCoordinator() -> Reader { Reader(found: found) }
  func makeUIView(context: Context) -> Preview {
    let view = Preview()
    view.layer.videoGravity = .resizeAspectFill
    view.layer.session = context.coordinator.session
    context.coordinator.start()
    return view
  }
  func updateUIView(_ view: Preview, context: Context) { context.coordinator.found = found }
  static func dismantleUIView(_ view: Preview, coordinator: Reader) { coordinator.stop() }

  final class Preview: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    override var layer: AVCaptureVideoPreviewLayer { super.layer as! AVCaptureVideoPreviewLayer }
  }

  final class Reader: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    var found: (String) -> Void
    private var last = ""
    private let queue = DispatchQueue(label: "ai.prospero.scanner")
    init(found: @escaping (String) -> Void) { self.found = found }

    func start() {
      queue.async { [session] in
        guard session.inputs.isEmpty, let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        if output.availableMetadataObjectTypes.contains(.qr) { output.metadataObjectTypes = [.qr] }
        session.startRunning()
      }
    }
    func stop() { queue.async { [session] in session.stopRunning() } }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
      guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, text != last else { return }
      last = text
      MainActor.assumeIsolated { found(text) }
    }
  }
}
