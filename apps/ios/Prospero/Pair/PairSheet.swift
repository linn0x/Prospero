import AVFoundation
import Network
import ProsperoKit
import SwiftUI

/// The first screen: what Prospero needs, and three ways to give it.
struct Welcome: View {
  var scan: () -> Void
  var manual: () -> Void
  @State private var expanded = false

  var body: some View {
    VStack(spacing: 0) {
      Illustration().frame(width: 228, height: 164).accessibilityHidden(true)
      Text("连接你的电脑").font(.system(size: 28, weight: .bold)).foregroundStyle(Theme.text).multilineTextAlignment(.center).padding(.top, 24)
        .accessibilityAddTraits(.isHeader)
      Text("在电脑上打开 Prospero 的配对页面，\n用手机扫描二维码。").font(.system(size: 17.5)).lineSpacing(6).foregroundStyle(Theme.textDim).multilineTextAlignment(.center).padding(.top, 12)
      Button(action: scan) {
        HStack(spacing: 10) {
          Image(systemName: "qrcode.viewfinder").font(.system(size: 21))
          Text("扫码配对").font(.system(size: 17, weight: .semibold))
        }
        .foregroundStyle(Theme.bg).frame(maxWidth: .infinity, minHeight: 54)
        .background(Theme.text, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
      }
      .buttonStyle(PressFade()).padding(.top, 36).padding(.bottom, 6)
      .accessibilityHint("打开相机扫描电脑上的配对二维码")
      Button(action: manual) {
        Text("手动输入配对码").font(.system(size: 17.5, weight: .semibold)).foregroundStyle(Theme.accent).padding(.horizontal, 10).frame(minHeight: 48)
      }.buttonStyle(PressFade())
      Button { expanded.toggle() } label: {
        HStack(spacing: 6) {
          Text("使用命令行配对").font(.system(size: 15.5)).foregroundStyle(Theme.textDim)
          Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 13.5)).foregroundStyle(Theme.textDim)
        }.padding(.horizontal, 10).frame(minHeight: 48)
      }.buttonStyle(PressFade())
      if expanded {
        Text("prosperod start\nprosperod pair").font(.custom("Menlo", size: 15.5)).foregroundStyle(Theme.text).textSelection(.enabled)
          .padding(14).background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      }
    }
    .frame(maxWidth: 360)
  }

  /// A computer with a prompt on it and a phone that has been let in, drawn as the old app drew them.
  private struct Illustration: View {
    private static func line(_ data: String) -> Path { SVGPath.parse(data) }
    private static let sparks = line("M20 55h-10m5-5v10m162-42h12m-6-6v12")
    private static let stand = line("M29 109h136M98 127v12m-22 0h44")
    private static let prompt = line("m52 58 13 12-13 12m24 0h22")
    private static let slots = line("M160 68h14m-14 69h14")
    private static let tick = line("m157 103 7 7 14-15")
    var body: some View {
      let round = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
      ZStack(alignment: .topLeading) {
        Circle().fill(Theme.accentBg).frame(width: 158, height: 158).offset(x: 33, y: 2)
        Self.sparks.stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
        Circle().fill(Theme.accent).frame(width: 6, height: 6).offset(x: 207, y: 66)
        RoundedRectangle(cornerRadius: 11).fill(Theme.surface).frame(width: 140, height: 94).offset(x: 28, y: 33)
        RoundedRectangle(cornerRadius: 11).stroke(Theme.text, lineWidth: 3).frame(width: 140, height: 94).offset(x: 28, y: 33)
        Self.stand.stroke(Theme.text, style: round)
        Self.prompt.stroke(Theme.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        RoundedRectangle(cornerRadius: 11).fill(Theme.accent).frame(width: 52, height: 86).offset(x: 141, y: 60)
        RoundedRectangle(cornerRadius: 11).stroke(Theme.bg, lineWidth: 5).frame(width: 52, height: 86).offset(x: 141, y: 60)
        Self.slots.stroke(Theme.onAccent, style: round)
        Self.tick.stroke(Theme.onAccent, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
      }
      .frame(width: 228, height: 164, alignment: .topLeading)
    }
  }
}

typealias PairSheet = PairScreen

/// Pairs with a computer: by its QR code, or by an address and the code as text.
struct PairScreen: View {
  @State var manual: Bool
  @Environment(AppModel.self) private var model
  @State private var code = ""
  @State private var address = ""
  @State private var camera = AVCaptureDevice.authorizationStatus(for: .video)
  @State private var nearby: [String] = []
  @State private var looked = false
  @State private var refusal: (title: String, message: String)?

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        tab("扫码配对", false)
        tab("IP + 配对码", true)
      }
      .padding(4).background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
      .padding(.horizontal, Theme.Space.md).padding(.vertical, Theme.Space.sm)
      if manual { typed } else { scanning }
    }
    .background(Theme.bg)
    .navigationTitle("配对电脑").navigationBarTitleDisplayMode(.inline)
        .alert(refusal?.title ?? "", isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } })) { Button("OK", role: .cancel) {} } message: { Text(refusal?.message ?? "") }
    .task { await look() }
  }

  private func tab(_ title: String, _ value: Bool) -> some View {
    Button { manual = value } label: {
      Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(manual == value ? Theme.text : Theme.textDim)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(manual == value ? Theme.surfaceRaised : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(manual == value ? [.isSelected] : [])
  }

  private var hint: String {
    if !nearby.isEmpty { return "已在本网络发现 \(nearby.count) 台：\(nearby.joined(separator: "、")) —— 扫描它的配对码" }
    if looked { return "未发现附近的电脑；请确认已允许本地网络访问，直接扫码不受影响" }
    return "正在发现同一网络里的电脑…也可以直接扫描配对码"
  }

  private var scanning: some View {
    VStack(spacing: 0) {
      ZStack(alignment: .bottom) {
        Color.black
        if camera == .authorized, Scanner.hasCamera {
          Scanner { found in pair(found, address: nil) }
        } else {
          VStack(spacing: Theme.Space.lg) {
            Text(camera == .denied || camera == .restricted ? "相机权限已关闭，可前往系统设置开启，或粘贴下方配对串。" : "允许相机后，对准电脑上的配对二维码即可连接。")
              .font(.system(size: 15.5)).lineSpacing(3).foregroundStyle(Theme.textDim).multilineTextAlignment(.center)
            Button {
              if camera == .notDetermined { Task { camera = await AVCaptureDevice.requestAccess(for: .video) ? .authorized : .denied } }
              else if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            } label: { Text(camera == .notDetermined ? "允许使用相机" : "打开系统设置").modifier(Filled()) }.buttonStyle(PressFade(to: 0.82))
          }
          .padding(Theme.Space.xl).frame(maxWidth: 360)
          .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
          .padding(Theme.Space.xl).frame(maxHeight: .infinity)
        }
        Text(hint).font(.system(size: 13.5)).foregroundStyle(.white).multilineTextAlignment(.center)
          .padding(.horizontal, 12).padding(.vertical, 8)
          .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
          .padding(.horizontal, 16).padding(.bottom, 16).allowsHitTesting(false)
      }
      .clipped()
      VStack(alignment: .leading, spacing: Theme.Space.sm) {
        HStack(spacing: Theme.Space.sm) {
          TextField("", text: $code, prompt: Text("粘贴 prospero://pair?d=… 配对串").foregroundStyle(Theme.textFaint))
            .font(.system(size: 14.5)).foregroundStyle(Theme.text).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.go)
            .onSubmit { if !trimmed.isEmpty { pair(code, address: nil) } }
            .padding(.horizontal, 12).frame(minHeight: 44).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
            .accessibilityLabel("配对串")
          Button(action: paste) {
            Text("粘贴").font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.accent).frame(minWidth: 48, minHeight: 44)
              .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
          }.buttonStyle(PressFade(to: 0.82)).accessibilityLabel("从剪贴板粘贴配对串")
          Button { pair(code, address: nil) } label: { Text("添加").modifier(Filled()) }
            .buttonStyle(PressFade(to: 0.82)).disabled(trimmed.isEmpty).opacity(trimmed.isEmpty ? 0.45 : 1).accessibilityLabel("添加配对电脑")
        }
        Text("首次连接请允许「本地网络」访问；若曾拒绝，可在系统设置中重新开启。").font(.system(size: 13.5)).lineSpacing(2).foregroundStyle(Theme.textDim)
      }
      .padding(.horizontal, Theme.Space.md).padding(.top, Theme.Space.md).padding(.bottom, Theme.Space.sm)
      .background(Theme.surface.ignoresSafeArea(edges: .bottom))
    }
  }

  private var typed: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Theme.Space.lg) {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
          Text("连接你的电脑").font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.text)
          Text("在电脑打开配对页面，或运行 prosperod pair，复制二维码下方的完整配对码。").font(.system(size: 13.5)).lineSpacing(2).foregroundStyle(Theme.textDim)
        }.padding(.vertical, Theme.Space.sm)
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
          Text("IP 地址").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text)
          TextField("", text: $address, prompt: Text("192.168.1.20 或 192.168.1.20:7423").foregroundStyle(Theme.textFaint))
            .font(.system(size: 14.5)).foregroundStyle(Theme.text).keyboardType(.asciiCapable).autocorrectionDisabled().textInputAutocapitalization(.never)
            .padding(.horizontal, 12).padding(.vertical, 12).modifier(Boxed())
            .accessibilityLabel("电脑 IP 地址，可包含端口")
          Text("选填；留空使用配对码中的地址。未填写端口时使用配对码中的端口。").font(.system(size: 12.5)).lineSpacing(3).foregroundStyle(Theme.textDim)
        }
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
          HStack {
            Text("配对码").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text)
            Spacer()
            Button(action: paste) { Text("粘贴").font(.system(size: 13.5, weight: .bold)).foregroundStyle(Theme.accent).frame(minWidth: 52, minHeight: 44, alignment: .trailing) }
              .buttonStyle(PressFade(to: 0.82)).accessibilityLabel("从剪贴板粘贴配对串")
          }
          TextField("", text: $code, prompt: Text("prospero://pair?d=…（电脑生成的完整配对码）").foregroundStyle(Theme.textFaint), axis: .vertical)
            .lineLimit(5...9).font(.system(size: 13.5)).foregroundStyle(Theme.text).autocorrectionDisabled().textInputAutocapitalization(.never)
            .padding(.horizontal, 12).padding(.vertical, 12).frame(minHeight: 112, alignment: .top).modifier(Boxed())
            .accessibilityLabel("电脑生成的完整配对码")
        }
        Button { pair(code, address: address) } label: { Text("添加设备").frame(maxWidth: .infinity).modifier(Filled()) }
          .buttonStyle(PressFade(to: 0.82)).disabled(trimmed.isEmpty).opacity(trimmed.isEmpty ? 0.45 : 1).accessibilityLabel("添加配对电脑")
      }
      .padding(Theme.Space.lg).frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.interactively)
  }

  private struct Filled: ViewModifier {
    func body(content: Content) -> some View {
      content.font(.system(size: 16.5, weight: .bold)).foregroundStyle(Theme.onAccent).padding(.horizontal, 16).frame(minHeight: 44)
        .background(Theme.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
    }
  }
  private struct Boxed: ViewModifier {
    func body(content: Content) -> some View {
      content.background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
    }
  }

  private var trimmed: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func paste() {
    if let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { code = text }
    else { refusal = ("剪贴板为空", "请先在电脑端复制配对串。") }
  }

  private func pair(_ text: String, address: String?) {
    do {
      try model.pair(code: text, address: address)
      Haptics.success()
      model.paired()
    } catch {
      Haptics.warning()
      refusal = Self.notice(error)
    }
  }

  /// The old app's alert for a code that was not taken: what kind of trouble, then the trouble.
  static func notice(_ error: any Error) -> (title: String, message: String) {
    switch error {
    case PairingProblem.badAddress: ("设备地址无效", words(error))
    case PairingProblem.wouldLoseRelay: ("中继凭证缺失", "这个配对码不含中继凭证。请在电脑运行 prosperod pair 后重新扫码配对。")
    case is RemoteHost.BadCode: ("配对码无效", words(error))
    default: ("无法保存配对", words(error))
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
    let stop = Task { try? await Task.sleep(for: .seconds(8)); looked = true; browser.cancel() }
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
