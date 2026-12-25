import ProsperoKit
import SwiftUI

/// One paired computer: how it is reached and what it is.
struct ComputerScreen: View {
  var computer: Computer
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var removing = false
  @State private var prompt: Prompt?
  @State private var usage: WireUsage?

  private var paired: PairedComputer { computer.paired }

  var body: some View {
    let state = LinkState(computer)
    Form {
      Section {
        LabeledContent("状态") { HStack(spacing: 6) { Circle().fill(state.color).frame(width: 8, height: 8); Text(state.text) } }
        if let trouble = Words.trouble(computer) { Text(trouble).font(.footnote).foregroundStyle(.secondary) }
        Picker("连接方式", selection: Binding(get: { paired.way }, set: { way in try? model.computers.change(computer.id) { $0.way = way }; model.sync() })) {
          Text("自动").tag(RemoteLink.Options.Way.auto)
          Text("仅直连").tag(RemoteLink.Options.Way.direct)
          if paired.host.hasRelay || paired.way == .relay { Text("仅中继").tag(RemoteLink.Options.Way.relay) }
        }
        if !computer.isOnline { Button("重新连接") { Haptics.light(); computer.wake() } }
        // Without a relay ticket and without an address only a new code can help.
        if !paired.host.hasRelay, paired.way == .relay || paired.host.addrs.isEmpty { Button("重新扫码配对", systemImage: "qrcode.viewfinder") { model.sheet = .pair } }
      } footer: {
        Text(paired.host.hasRelay ? "自动：同一网络下直连，否则走中继。" : "这次配对没有中继，只能在同一网络或能直达电脑地址时连接。")
      }
      Section {
        ForEach(paired.host.addrs, id: \.self) { address in
          HStack { Text(address).font(.callout.monospaced()); Spacer(); if address == paired.host.lastGoodAddr { Image(systemName: "checkmark").foregroundStyle(.secondary) } }
        }
        .onDelete { places in let gone = places.map { paired.host.addrs[$0] }; change { host in host.addrs.removeAll { gone.contains($0) }; if let last = host.lastGoodAddr, gone.contains(last) { host.lastGoodAddr = nil } } }
        Button("添加地址", systemImage: "plus") { addAddress() }
        Button { setPort() } label: { LabeledContent("端口", value: String(paired.host.port)).foregroundStyle(.primary) }
        if let relay = paired.host.relay { LabeledContent("中继") { Text(relay.url).font(.footnote.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled) } }
        else { LabeledContent("中继", value: "未配置") }
      } header: { Text("地址") } footer: {
        Text(paired.host.hasRelay ? "改地址或端口不影响配对。" : "改地址或端口不影响配对。中继只能由配对码带来：需要时请重新扫码配对。")
      }
      ForEach((usage?.accounts ?? []).filter { !$0.windows.isEmpty }, id: \.self) { account in
        Section(Agents.name(account.agent.rawValue) + (account.accountName.map { " · " + $0 } ?? "")) { ForEach(account.windows, id: \.label) { UsageBar(window: $0) } }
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
    .sheet(item: $prompt) { PromptSheet(prompt: $0) }
    // The limits of the default accounts, read again every minute while the page shows.
    .task(id: computer.isOnline) {
      while computer.isOnline, !Task.isCancelled {
        if let found = try? await computer.usage() { usage = found }
        try? await Task.sleep(for: .seconds(60))
      }
    }
    .confirmationDialog("删除“\(paired.host.name)”？", isPresented: $removing, titleVisibility: .visible) {
      Button("删除配对", role: .destructive) { model.remove(computer.id) }
    } message: { Text("这台手机上的配对凭据会一并删除，之后需要重新扫码才能连接。") }
  }

  private func change(_ change: (inout RemoteHost) -> Void) {
    try? model.computers.change(computer.id) { change(&$0.host) }
    model.sync()
  }
  private func addAddress() {
    prompt = Prompt(title: "添加地址", message: "例如 192.168.1.5；写上端口（192.168.1.5:4343）会一并改端口。", placeholder: "192.168.1.5", action: "添加") { text in
      guard let (name, port) = Computers.address(text) else { return "地址写法不对，例如 192.168.1.5 或 192.168.1.5:4343。" }
      guard paired.host.addrs.count < 64 else { return "地址太多了，请先删掉不用的。" }
      change { host in if !host.addrs.contains(name) { host.addrs.append(name) }; if let port { host.port = port } }
      return nil
    }
  }
  private func setPort() {
    prompt = Prompt(title: "端口", message: "电脑上的 Prospero 监听的端口，所有地址共用。", placeholder: "4343", text: String(paired.host.port)) { text in
      guard let port = UInt16(text), port > 0 else { return "端口是 1 到 65535 之间的数字。" }
      change { $0.port = port }
      return nil
    }
  }

  private static func platform(_ name: String) -> String { switch name { case "darwin", "macos": "macOS"; case "linux": "Linux"; case "win32", "windows": "Windows"; default: name } }
  private static func lasted(_ seconds: Double) -> String {
    let minutes = Int(seconds) / 60
    return minutes < 60 ? "\(minutes) 分钟" : minutes < 1440 ? "\(minutes / 60) 小时 \(minutes % 60) 分钟" : "\(minutes / 1440) 天 \(minutes % 1440 / 60) 小时"
  }
}
