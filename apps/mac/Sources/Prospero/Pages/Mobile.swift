import CoreImage.CIFilterBuiltins
import ProsperoKit
import SwiftUI

/// The phones and computers that may use this Mac, and a code for a new one.
struct MobilePage: View {
  let app: AppModel
  @State private var work: Work
  @State private var devices: [Device]?
  @State private var name = L("My phone", "我的手机")
  @State private var shell = true
  @State private var orchestration = true
  @State private var code: String?
  @State private var adding = false
  init(app: AppModel) { self.app = app; _work = State(initialValue: Work(app)) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      PageHeader(title: L("Phones", "手机"), about: L("Follow sessions, answer questions and manage agents from another device.", "在其他设备上查看会话、回复问题并管理 Agent。")) {
        if code == nil, !adding { Button { adding = true; work.notice = nil } label: { IconLabel(L("Add Device", "添加设备"), "plus") }.buttonStyle(PillStyle(prominent: true)).disabled(app.store.link != .online) }
      }
      Outcome(work: work)
      if app.store.link != .online { Notice(kind: .warning, text: L("The background service is offline.", "后台服务离线。")).padding(.bottom, 16) }
      if let code { Section(L("Scan with the Prospero app", "用手机上的 Prospero 扫码")) { Row { result(code) } } } else if adding { Section(L("New device", "新设备")) { form } }
      if let devices {
        if devices.isEmpty { if !adding, code == nil { Empty(icon: "smartphone", title: L("No devices are paired yet.", "还没有已配对设备。")).padding(.bottom, 24) } }
        else { Section(L("Paired devices", "已配对设备")) { ForEach(devices) { device in row(device) } } }
      }
      RelaySettings(app: app)
    }
    // A phone that connects for the first time changes only the daemon's own list.
    .task(id: app.store.link) { while !Task.isCancelled { await load(); try? await Task.sleep(for: .seconds(3)) } }
  }

  private func load() async { if let client = app.store.client, let found = try? await client.devices(), found != devices { devices = found } }

  private func row(_ device: Device) -> some View {
    Row {
      HStack(spacing: 12) {
        Image(nsImage: Icon.image("smartphone", 18)).foregroundStyle(Color(Theme.muted)).frame(width: 20)
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(device.name).font(.ui(size: 13, weight: .medium)).lineLimit(1).help(device.name)
            if !device.allowShell { Tag(text: L("Read only", "只读")) } else if !device.allowOrchestration { Tag(text: L("No tasks", "不可派发任务")) }
            if device.relayReady { Tag(text: "Relay") }
          }
          Text(device.bound ? device.lastSeenAt.map { L("Last seen ", "上次连接 ") + Self.when($0) } ?? L("Paired", "已绑定") : L("Waiting for its first connection", "等待首次连接"))
            .font(.ui(size: 12)).foregroundStyle(Color(Theme.muted))
        }
        Spacer(minLength: 0)
        PlainIcon(icon: "trash-2", name: L("Revoke \(device.name)", "撤销设备 \(device.name)")) { revoke(device) }.disabled(work.busy != nil)
      }
    }
  }
  private static func when(_ time: Int64) -> String {
    Date(timeIntervalSince1970: Double(time) / 1000).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: L("en_US", "zh_CN"))))
  }

  private func revoke(_ device: Device) {
    app.confirm(L("Revoke “\(device.name)”?", "撤销设备“\(device.name)”？"), L("It loses access at once and must be paired again.", "该设备会立即失去访问权限，需要重新配对才能使用。"), L("Revoke", "撤销")) {
      work.run("revoke") { client in
        try await client.revoke(device: device.id)
        await load()
        return L("Revoked “\(device.name)”", "已撤销设备“\(device.name)”")
      }
    }
  }

  @ViewBuilder private var form: some View {
    SettingRow(title: L("Device name", "设备名称")) { Field(name: L("Device name", "设备名称"), text: $name, limit: 80).frame(width: 220) }
    SettingRow(title: L("Allow terminals and agent sessions", "允许终端与 Agent 会话"), about: L("Off, the device can only read.", "关闭后该设备只能查看。")) {
      Toggle("", isOn: Binding { shell } set: { shell = $0; if !$0 { orchestration = false } }).toggleStyle(Switch(name: L("Allow terminals and agent sessions", "允许终端与 Agent 会话")))
    }
    SettingRow(title: L("Allow creating tasks and starting workers", "允许创建任务与派发 worker")) {
      Toggle("", isOn: $orchestration).toggleStyle(Switch(name: L("Allow creating tasks and starting workers", "允许创建任务与派发 worker"))).disabled(!shell)
    }
    Row {
      HStack(spacing: 8) {
        Spacer()
        Button(L("Cancel", "取消")) { adding = false }.buttonStyle(PillStyle())
        Button(work.busy == "pair" ? L("Creating…", "正在生成…") : L("Create QR Code", "生成二维码")) { make() }.buttonStyle(PillStyle(prominent: true)).disabled(work.busy != nil || !Pairing.accepts(name: name))
      }
    }
  }

  private func make() {
    work.run("pair") { client in
      code = try await client.pair(name: name, shell: shell, orchestration: orchestration)
      await load()
      return nil
    }
  }

  private func result(_ code: String) -> some View {
    VStack(spacing: 10) {
      if let picture = Self.picture(code) {
        Image(nsImage: picture).interpolation(.none).resizable().frame(width: 240, height: 240).padding(8).background(RoundedRectangle(cornerRadius: 10).fill(.white))
          .accessibilityLabel(L("Pairing QR code", "配对二维码"))
      } else {
        Notice(kind: .warning, text: L("The QR code is unavailable. Copy the pairing code and enter it by hand.", "二维码暂不可用，请复制配对串手动输入。"))
      }
      Text(L("This code gives access to your Mac. Do not photograph or forward it.", "配对内容含访问凭据，请勿截图或转发。")).font(.ui(size: 12)).foregroundStyle(Color(Theme.yellow)).multilineTextAlignment(.center)
      HStack(spacing: 8) {
        Button { Clipboard.set(code); work.notice = L("Pairing code copied", "配对串已复制") } label: { IconLabel(L("Copy Pairing Code", "复制配对串"), "copy") }.buttonStyle(PillStyle())
        Button(L("Done", "完成")) { self.code = nil; adding = false; work.notice = nil }.buttonStyle(PillStyle())
      }
    }
    .frame(maxWidth: .infinity).padding(.vertical, 8)
  }

  /// Always dark on white: cameras need the contrast in both themes.
  static func picture(_ text: String) -> NSImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(text.utf8)
    filter.correctionLevel = "L"
    guard let code = filter.outputImage else { return nil }
    let colors = CIFilter.falseColor()
    colors.inputImage = code
    colors.color0 = CIColor(red: 0.067, green: 0.075, blue: 0.094)
    colors.color1 = .white
    guard let image = colors.outputImage, let bitmap = CIContext().createCGImage(image, from: image.extent) else { return nil }
    return NSImage(cgImage: bitmap, size: image.extent.size)
  }
}

private struct RelaySettings: View {
  let app: AppModel
  @State private var work: Work
  @State private var relay: Relay?
  @State private var address: String?
  init(app: AppModel) { self.app = app; _work = State(initialValue: Work(app)) }

  private var state: (String, NSColor) {
    guard let relay, relay.runtime.enabled else { return (L("Disabled", "未启用"), Theme.muted) }
    return switch relay.runtime.state {
    case "online": (L("Connected", "已连接"), Theme.green)
    case "connecting", "syncing": (L("Connecting", "正在连接"), Theme.yellow)
    case "error": (L("Connection error", "连接异常"), Theme.red)
    default: (L("Waiting to connect", "等待连接"), Theme.muted)
    }
  }

  var body: some View {
    let text = address ?? relay?.configuredUrl ?? "", valid = Relay.accepts(text), on = relay?.runtime.enabled == true
    Section(title: L("Relay", "中继"), about: L("Optional: your own relay server, to reach this Mac from outside your network.", "可选。使用自己的中继服务器，在外网也能访问这台电脑。")) {
      SettingRow(title: L("Use a relay", "使用中继"), about: on ? relay?.runtime.lastError ?? "" : "") {
        HStack(spacing: 10) {
          if on { HStack(spacing: 6) { Circle().fill(Color(state.1)).frame(width: 7, height: 7); Text(state.0).font(.ui(size: 12)).foregroundStyle(Color(Theme.muted)) } }
          Toggle("", isOn: Binding { on } set: { on in
            if on { apply(text) } else { change(L("Relay disabled", "中继已关闭")) { try await $0.setRelay(enabled: false) } }
          }).toggleStyle(Switch(name: L("Use a relay", "使用中继"))).disabled(!valid)
        }
      }
      SettingRow(title: L("Address", "地址"), about: valid ? "" : L("Use a wss:// address without a name, password or fragment", "请输入有效的 wss:// 地址，不包含账号、密码或片段")) {
        HStack(spacing: 8) {
          if on, address != nil, valid { Button(L("Apply", "应用")) { apply(text) }.buttonStyle(PillStyle(prominent: true, small: true)) }
          Field(name: L("Relay address", "中继地址"), text: Binding { text } set: { address = $0 }, prompt: relay?.effectiveUrl ?? "wss://relay.example.com", mono: true, invalid: !valid).frame(width: 280)
        }
      }
      if on {
        SettingRow(title: L("Key", "密钥"), about: relay?.rePairRequired == true ? L("Some devices were paired before the relay was set up. Pair them again to use it.", "部分设备在启用中继前配对，需要重新配对才能通过中继访问。") : L("After a change every device must be paired again.", "轮换后所有设备都需要重新配对。")) {
          Button(L("Change…", "轮换…")) {
            app.confirm(L("Change the relay key?", "轮换中继密钥？"), L("Every device must be paired again.", "所有设备都需要重新配对。"), L("Change Key", "轮换密钥")) {
              change(L("Relay key changed", "中继密钥已轮换")) { try await $0.setRelay(rotateKey: true) }
            }
          }.buttonStyle(PillStyle())
        }
      }
    } actions: {}
    .disabled(work.busy != nil || app.store.link != .online)
    .task(id: app.store.link) { while !Task.isCancelled { await read(); try? await Task.sleep(for: .seconds(2)) } }
    Outcome(work: work)
  }

  private func apply(_ text: String) {
    let next = address == nil ? nil : text.trimmingCharacters(in: .whitespaces)
    change(L("Relay enabled", "中继已启用")) { try await $0.setRelay(enabled: true, url: next) }
  }

  private func read() async { if work.busy == nil, let next = try? await app.store.client?.relay(), work.busy == nil, next != relay { relay = next } }
  private func change(_ done: String, _ request: @escaping @Sendable (DaemonClient) async throws -> Relay) {
    work.run("relay") { client in relay = try await request(client); address = nil; return done }
  }
}
