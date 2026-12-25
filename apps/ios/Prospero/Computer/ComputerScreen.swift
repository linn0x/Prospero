import ProsperoKit
import SwiftUI

/// One paired computer: how it is reached and what it is.
struct ComputerScreen: View {
  var computer: Computer
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var removing = false

  private var paired: PairedComputer { computer.paired }

  var body: some View {
    let state = LinkState(computer)
    Form {
      Section {
        LabeledContent("状态") { HStack(spacing: 6) { Circle().fill(state.color).frame(width: 8, height: 8); Text(state.text) } }
        if case .failed(let problem) = computer.state { Text(Words.problem(problem)).font(.footnote).foregroundStyle(.secondary) }
        Picker("连接方式", selection: Binding(get: { paired.way }, set: { way in try? model.computers.change(computer.id) { $0.way = way }; model.sync() })) {
          Text("自动").tag(RemoteLink.Options.Way.auto)
          Text("仅直连").tag(RemoteLink.Options.Way.direct)
          if paired.host.hasRelay { Text("仅中继").tag(RemoteLink.Options.Way.relay) }
        }
        if !computer.isOnline { Button("重新连接") { Haptics.light(); computer.wake() } }
      } footer: {
        Text(paired.host.hasRelay ? "自动：同一网络下直连，否则走中继。" : "这次配对没有中继，只能在同一网络或能直达电脑地址时连接。")
      }
      Section("地址") {
        ForEach(paired.host.addrs, id: \.self) { address in
          HStack { Text("\(address):\(String(paired.host.port))").font(.callout.monospaced()); Spacer(); if address == paired.host.lastGoodAddr { Image(systemName: "checkmark").foregroundStyle(.secondary) } }
        }
      }
      if let info = computer.info {
        Section("系统") {
          if let platform = info.platform { LabeledContent("系统", value: [Self.platform(platform), info.osVersion, info.arch == "aarch64" ? "Apple 芯片" : info.arch].compactMap { $0 }.joined(separator: " · ")) }
          if let cpus = info.cpus { LabeledContent("处理器", value: "\(cpus) 核" + (info.loadAvg?.first.map { String(format: " · 负载 %.2f", $0) } ?? "")) }
          if let total = info.memTotal, let free = info.memFree { LabeledContent("内存", value: "\(Words.bytes(Int64(total - free))) / \(Words.bytes(Int64(total)))") }
          if let uptime = info.uptimeSec { LabeledContent("已开机", value: Self.lasted(uptime)) }
          LabeledContent("Prospero", value: "\(info.daemonVersion) · 协议 \(info.protocolVersion)")
        }
      }
      Section {
        Button("账号与模型源", systemImage: "person.crop.circle") { model.push(.accounts(host: computer.id)) }
        Button("重新配对", systemImage: "qrcode.viewfinder") { model.sheet = .pair }
        Button("删除配对", systemImage: "trash", role: .destructive) { removing = true }
      }
    }
    .navigationTitle(paired.host.name).navigationBarTitleDisplayMode(.inline)
    .confirmationDialog("删除“\(paired.host.name)”？", isPresented: $removing, titleVisibility: .visible) {
      Button("删除配对", role: .destructive) { model.remove(computer.id) }
    } message: { Text("这台手机上的配对凭据会一并删除，之后需要重新扫码才能连接。") }
  }

  private static func platform(_ name: String) -> String { switch name { case "darwin", "macos": "macOS"; case "linux": "Linux"; case "win32", "windows": "Windows"; default: name } }
  private static func lasted(_ seconds: Double) -> String {
    let minutes = Int(seconds) / 60
    return minutes < 60 ? "\(minutes) 分钟" : minutes < 1440 ? "\(minutes / 60) 小时 \(minutes % 60) 分钟" : "\(minutes / 1440) 天 \(minutes % 1440 / 60) 小时"
  }
}
