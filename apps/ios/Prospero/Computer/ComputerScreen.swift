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

  @State private var machine = false
  @State private var address = ""
  @State private var port = ""

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        summary
        if let trouble = Words.trouble(computer) { note(trouble, color: Theme.danger) }

        title("连接方式")
        note("自动会同时竞速直连与中继，最先完成端到端握手的一条线路胜出。")
        radio(.auto, "自动", "同时尝试可用线路")
        radio(.direct, "直连", "只连接电脑地址")
        radio(.relay, "中继", "只通过中继连接")
        Text("当前实际路径：" + path).font(.system(size: 12)).foregroundStyle(Theme.accent)

        title("连接地址")
        note("连接时会并发尝试全部地址,最先握手成功的胜出。切换网络后通常仍是同一条,所以多留几条不会变慢。")
        ForEach(paired.host.addrs, id: \.self) { item in
          HStack(spacing: Theme.Space.md) {
            (Text(item).foregroundStyle(Theme.text) + Text(item == good ? "  · 上次成功" : "").foregroundStyle(Theme.textDim))
              .font(.system(size: 14)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Button { change { host in host.addrs.removeAll { $0 == item }; if host.lastGoodAddr == item { host.lastGoodAddr = nil } } } label: {
              Image(systemName: "trash").font(.system(size: 16)).foregroundStyle(Theme.danger).frame(width: 36, height: 36)
            }.buttonStyle(PressFade()).accessibilityLabel("删除地址 \(item)")
          }
          .padding(.vertical, 2).overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
        }
        HStack(spacing: Theme.Space.sm) {
          input("新增地址(IP 或主机名)", text: $address).onSubmit(add)
          small("添加", action: add)
        }

        title("端口")
        HStack(spacing: Theme.Space.sm) {
          input(String(paired.host.port), text: $port).keyboardType(.numberPad)
          small("保存") {
            guard let value = UInt16(port.trimmingCharacters(in: .whitespaces)), value > 0 else { return model.say("端口是 1 到 65535 之间的数字") }
            change { $0.port = value }; port = ""; model.say("端口已保存")
          }
        }

        title("中继")
        if let relay = paired.host.relay {
          note("中继 ticket 已安全保存在本机，不会显示或写入地址簿。这里只能查看或更改 URL。")
          Text(relay.url).font(.custom("Menlo", size: 12)).foregroundStyle(Theme.text).lineLimit(2).textSelection(.enabled)
            .padding(.horizontal, 10).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading).modifier(Box())
        } else {
          note("这台主机没有中继凭证，不能保存中继模式。", color: Theme.danger)
          Button { model.push(.pair(manual: false)) } label: { Text("重新扫码配对").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent).padding(.horizontal, 12).frame(minHeight: 44) }
            .buttonStyle(PressFade())
        }
        note("改地址、端口或 URL 不影响配对凭证。缺少中继 ticket 时必须重新扫码，不能手动补填。").padding(.top, Theme.Space.lg)

        Button { removing = true } label: { Text("删除配对").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.danger).frame(maxWidth: .infinity, minHeight: 44) }
          .buttonStyle(PressRow(radius: 8, fill: Theme.surface)).padding(.top, Theme.Space.sm)
      }
      .padding(Theme.Space.lg).frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.interactively)
    .background(Theme.bg)
    .navigationTitle(paired.host.name).navigationBarTitleDisplayMode(.inline)
    .sheet(item: $prompt) { PromptSheet(prompt: $0) }
    .sheet(isPresented: $machine) { machineSheet }
    // The limits of the default accounts, read again every minute while the page shows.
    .task(id: computer.isOnline) {
      while computer.isOnline, !Task.isCancelled {
        if let found = try? await computer.usage() { usage = found }
        try? await Task.sleep(for: .seconds(60))
      }
    }
    .alert("移除「\(paired.host.name)」的配对？", isPresented: $removing) {
      Button("取消", role: .cancel) {}
      Button("删除", role: .destructive) { model.remove(computer.id) }
    } message: { Text("凭证会从这台手机删除，再次使用需要重新扫码配对。") }
  }

  /// The address that answered last; with only one there is no doubt which.
  private var good: String? { paired.host.lastGoodAddr ?? (paired.host.addrs.count == 1 ? paired.host.addrs[0] : nil) }
  private var path: String {
    if case .online(let relay) = computer.state { return (relay ? "中继" : "直连") + (relay ? "" : good.map { " · " + $0 } ?? "") }
    return "尚未连接"
  }

  private func title(_ text: String) -> some View { Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, Theme.Space.md).accessibilityAddTraits(.isHeader) }
  private func note(_ text: String, color: Color = Theme.textDim) -> some View { Text(text).font(.system(size: 12)).lineSpacing(3).foregroundStyle(color) }
  private struct Box: ViewModifier {
    func body(content: Content) -> some View {
      content.background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
    }
  }
  private func input(_ placeholder: String, text: Binding<String>) -> some View {
    TextField("", text: text, prompt: Text(placeholder).foregroundStyle(Theme.textFaint))
      .font(.system(size: 14)).foregroundStyle(Theme.text).autocorrectionDisabled().textInputAutocapitalization(.never)
      .padding(.horizontal, 10).frame(minHeight: 44).modifier(Box()).accessibilityLabel(placeholder)
  }
  private func small(_ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Text(label).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent).padding(.horizontal, Theme.Space.lg).frame(minHeight: 44) }
      .buttonStyle(PressRow(radius: 8, fill: Theme.surfaceRaised))
  }
  private func radio(_ way: RemoteLink.Options.Way, _ label: String, _ detail: String) -> some View {
    let on = paired.way == way, off = way == .relay && !paired.host.hasRelay
    return Button {
      try? model.computers.change(computer.id) { $0.way = way }
      model.sync(); model.say("已选择" + label)
    } label: {
      HStack(spacing: 10) {
        Circle().strokeBorder(on ? Theme.accent : Theme.textFaint, lineWidth: 2).frame(width: 18, height: 18)
          .background { if on { Circle().fill(Theme.accent) } }
        VStack(alignment: .leading, spacing: 1) {
          Text(label).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
          Text(detail).font(.system(size: 11)).foregroundStyle(Theme.textDim)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 48)
    }
    .buttonStyle(PressRow(radius: 8, fill: on ? Theme.accentBg : Theme.surface))
    .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(on ? Theme.accent : Theme.border, lineWidth: Theme.hairline) }
    .disabled(off).opacity(off ? 0.45 : 1)
    .accessibilityAddTraits(on ? [.isSelected] : [])
  }
  private func add() {
    let text = address.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return }
    guard let (name, port) = Computers.address(text) else { return model.say("地址写法不对，例如 192.168.1.5 或 192.168.1.5:4343") }
    guard paired.host.addrs.count < 64 else { return model.say("地址太多了，请先删掉不用的") }
    change { host in if !host.addrs.contains(name) { host.addrs.append(name) }; if let port { host.port = port } }
    address = ""; model.say("已添加 " + name)
  }

  // MARK: The machine

  /// The quota left of each agent's default account, as the old pills said it.
  private var quotas: [(agent: String, text: String)] {
    var seen = Set<String>()
    return (usage?.accounts ?? []).filter { seen.insert($0.agent.rawValue).inserted }.map { account in
      let worst = account.windows.map(\.utilization).max()
      return (account.agent.rawValue, worst.map { "\(Int(($0 > 1 ? $0 : $0 * 100).rounded()))%" } ?? (account.available ? "无限流" : "—"))
    }
  }

  private var summary: some View {
    let state = LinkState(computer)
    let line: String = if case .online(let relay) = computer.state { ["已连接", computer.latency.map { "\($0)ms" }, relay ? "中继" : "直连"].compactMap { $0 }.joined(separator: " · ") } else { state.detail.components(separatedBy: " · ").first ?? state.text }
    return Button { machine = true } label: {
      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: 8) {
          StatusDot(color: state.color, size: 7)
          Text(line).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
          if let free = computer.info?.memFree { Text(Words.bytes(Int64(free)) + " 可用").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Theme.textFaint) }
          Image(systemName: "chevron.right").font(.system(size: 14)).foregroundStyle(Theme.textFaint)
        }
        if !quotas.isEmpty {
          HStack(spacing: 6) {
            ForEach(quotas, id: \.agent) { item in
              HStack(spacing: 5) {
                AgentGlyph(agent: item.agent, size: 12)
                Text(item.agent).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.textDim)
                Text(item.text).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.textDim)
              }
              .padding(.horizontal, 8).padding(.vertical, 4).background(Theme.surfaceRaised, in: Capsule())
            }
          }
        }
      }
      .padding(.horizontal, 12).padding(.vertical, 11)
    }
    .buttonStyle(PressRow(radius: 16, fill: Theme.surface))
    .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
    .accessibilityLabel("这台机器，\(line)")
  }

  private var machineSheet: some View {
    SheetScaffold(title: "这台机器") {
      SheetRow(label: "名称", value: computer.info?.name ?? paired.host.name)
      if let info = computer.info {
        if let platform = info.platform { SheetRow(label: "系统", value: [Self.platform(platform), info.osVersion].compactMap { $0 }.joined(separator: " ")) }
        if let arch = info.arch { SheetRow(label: "架构", value: arch) }
        if let cpus = info.cpus { SheetRow(label: "CPU", value: "\(cpus) 核") }
        if let total = info.memTotal, let free = info.memFree { SheetRow(label: "内存", value: "\(Words.bytes(Int64(free))) 可用 / \(Words.bytes(Int64(total)))") }
        if let load = info.loadAvg, !load.isEmpty { SheetRow(label: "负载", value: load.map { String(format: "%.2f", $0) }.joined(separator: " · ")) }
        if let uptime = info.uptimeSec { SheetRow(label: "开机", value: Self.lasted(uptime)) }
        if let started = info.daemonStartedAt { SheetRow(label: "daemon 运行", value: Self.lasted(Date().timeIntervalSince1970 - Double(started) / 1000)) }
        SheetRow(label: "daemon 版本", value: "\(info.daemonVersion) · 协议 v\(info.protocolVersion)")
      }
      SheetRow(label: "当前路径", value: path)
      let accounts = (usage?.accounts ?? []).filter { !$0.windows.isEmpty }
      if !accounts.isEmpty {
        Text("Code Agent").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.textDim).padding(.top, Theme.Space.md).padding(.bottom, Theme.Space.xs)
        ForEach(accounts, id: \.self) { account in
          Text(Agents.name(account.agent.rawValue) + (account.accountName.map { " · " + $0 } ?? "")).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, Theme.Space.sm)
          ForEach(account.windows, id: \.label) { UsageBar(window: $0) }
        }
      }
      ActionRow(label: "账号与模型源", detail: "管理当前电脑的 Agent 登录态与模型源", symbol: "command") { machine = false; model.push(.accounts(host: computer.id)) }
    }
  }

  private func change(_ change: (inout RemoteHost) -> Void) {
    try? model.computers.change(computer.id) { change(&$0.host) }
    model.sync()
  }
  private static func platform(_ name: String) -> String { switch name { case "darwin", "macos": "macOS"; case "linux": "Linux"; case "win32", "windows": "Windows"; default: name } }
  private static func lasted(_ seconds: Double) -> String {
    let minutes = Int(seconds) / 60
    return minutes < 60 ? "\(minutes) 分钟" : minutes < 1440 ? "\(minutes / 60) 小时 \(minutes % 60) 分钟" : "\(minutes / 1440) 天 \(minutes % 1440 / 60) 小时"
  }
}
