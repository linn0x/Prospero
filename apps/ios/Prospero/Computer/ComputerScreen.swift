import ProsperoKit
import SwiftUI

/// How one paired computer is reached: the way, its addresses, its port and its relay. The old app's "edit host" page.
struct ComputerScreen: View {
  var computer: Computer
  @Environment(AppModel.self) private var model
  @State private var address = ""
  @State private var port = ""
  @State private var relay = ""
  @State private var refusal: Refusal?

  private struct Refusal { var title: String; var message = ""; var rescan = false }
  private var paired: PairedComputer { computer.paired }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        title("连接方式")
        note("自动会同时竞速直连与中继，最先完成端到端握手的一条线路胜出。")
        VStack(spacing: 8) {
          radio(.auto, "自动", "同时尝试可用线路")
          radio(.direct, "直连", "只连接电脑地址")
          radio(.relay, "中继", "只通过中继连接")
        }.padding(.top, 2)
        Text("当前实际路径：" + path).font(.system(size: 13.5)).lineHeight(.exact(points: 18)).foregroundStyle(Theme.accent)

        title("连接地址")
        note("连接时会并发尝试全部地址,最先握手成功的胜出。切换网络后通常仍是同一条, 所以多留几条不会变慢。")
        if paired.host.addrs.isEmpty {
          if paired.way != .direct, paired.host.hasRelay { note("未设置直连地址；可通过中继连接。") } else { warn("没有可用的直连地址，请添加电脑地址或选择已配置的中继。") }
        }
        ForEach(paired.host.addrs, id: \.self) { item in
          HStack(spacing: Theme.Space.md) {
            Text(item + (paired.host.lastGoodAddr == item ? "  · 上次成功" : "")).font(.system(size: 15.5)).monospacedDigit().foregroundStyle(Theme.text)
              .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Button {
              guard paired.host.addrs.count > 1 || (paired.host.hasRelay && paired.way != .direct) else {
                refusal = Refusal(title: "需要保留一个直连地址", message: "请先添加新地址，或切换到可用的中继。"); return
              }
              guard save({ value in
                value.host.addrs.removeAll { $0 == item }
                if value.host.lastGoodAddr == item { value.host.lastGoodAddr = nil }
              }) else { return }
              model.say("已移除 " + item)
            } label: { Image(systemName: "trash").font(.system(size: 15.5)).foregroundStyle(Theme.danger).frame(width: 16, height: 16).contentShape(Rectangle().inset(by: -8)) }
              .buttonStyle(PressFade()).accessibilityLabel("删除地址 \(item)")
          }
          .padding(.vertical, 11).overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: Theme.hairline) }
        }
        HStack(spacing: Theme.Space.sm) {
          input("新增地址(IP 或主机名)", text: $address).keyboardType(.numbersAndPunctuation).submitLabel(.done).onSubmit(add)
          small("添加", action: add)
        }

        title("端口")
        HStack(spacing: Theme.Space.sm) {
          input("", text: $port).keyboardType(.numberPad).onSubmit(savePort).accessibilityLabel("端口")
          small("保存", action: savePort)
        }

        title("中继")
        if paired.host.relay != nil {
          note("中继 ticket 已安全保存在本机，不会显示或写入地址簿。这里只能查看或更改 URL。")
          HStack(spacing: Theme.Space.sm) {
            input("wss://relay.example.com/v1", text: $relay).keyboardType(.URL).submitLabel(.done).onSubmit(saveRelay).accessibilityLabel("中继 URL")
            small("保存", action: saveRelay).accessibilityLabel("保存中继 URL")
          }
        } else {
          VStack(alignment: .leading, spacing: 8) {
            warn("这台主机没有中继凭证，不能保存中继模式。")
            Button { model.push(.pair(manual: false)) } label: { Text("重新扫码配对").font(.system(size: 15.5)).foregroundStyle(Theme.accent).padding(.horizontal, 12).padding(.vertical, 10) }
              .buttonStyle(PressFade()).accessibilityLabel("重新扫码配对以设置中继")
          }.padding(.vertical, 4)
        }
        Text("改地址、端口或 URL 不影响配对凭证。缺少中继 ticket 时必须重新扫码，不能手动补填。").font(.system(size: 12.5)).lineHeight(.exact(points: 16)).foregroundStyle(Theme.textFaint).padding(.top, 18)
      }
      .padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollDismissesKeyboard(.interactively)
    .background(Theme.bg)
    .navigationTitle(paired.host.name).navigationBarTitleDisplayMode(.inline)
    .onAppear { port = String(paired.host.port); relay = paired.host.relay?.url ?? "" }
    .alert(refusal?.title ?? "", isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } })) {
      if refusal?.rescan == true {
        Button("取消", role: .cancel) {}
        Button("重新扫码") { model.push(.pair(manual: false)) }
      } else { Button("OK", role: .cancel) {} }
    } message: { Text(refusal?.message ?? "") }
  }

  private var path: String {
    guard case .online(let relay) = computer.state else { return "尚未连接" }
    let reached = paired.host.lastGoodAddr ?? (paired.host.addrs.count == 1 ? paired.host.addrs[0] : nil)
    return relay ? "中继" : "直连" + (reached.map { " · " + $0 } ?? "")
  }

  private func title(_ text: String) -> some View { Text(text).font(.system(size: 16.5, weight: .semibold)).foregroundStyle(Theme.text).padding(.top, 12).accessibilityAddTraits(.isHeader) }
  private func note(_ text: String) -> some View { Text(text).font(.system(size: 13.5)).lineHeight(.exact(points: 17)).foregroundStyle(Theme.textDim) }
  private func warn(_ text: String) -> some View { Text(text).font(.system(size: 14.5)).foregroundStyle(Theme.danger).padding(.vertical, 6) }
  private func input(_ placeholder: String, text: Binding<String>) -> some View {
    TextField("", text: text, prompt: Text(placeholder).foregroundStyle(Theme.textFaint))
      .font(.system(size: 15.5)).foregroundStyle(Theme.text).tint(Theme.accent).autocorrectionDisabled().textInputAutocapitalization(.never)
      .padding(.horizontal, 12).frame(height: 37).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
      .accessibilityLabel(placeholder)
  }
  private func small(_ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Text(label).font(.system(size: 15.5)).foregroundStyle(Theme.accent).padding(.horizontal, 16).padding(.vertical, 10).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8)) }
      .buttonStyle(PressFade())
  }
  private func radio(_ way: RemoteLink.Options.Way, _ label: String, _ hint: String) -> some View {
    let on = paired.way == way
    return Button {
      guard way != .relay || paired.host.hasRelay else { refusal = Refusal(title: "中继凭证缺失", message: "中继 ticket 只会由配对二维码提供。请重新扫码配对。", rescan: true); return }
      guard way != .direct || !paired.host.addrs.isEmpty else { refusal = Refusal(title: "请先添加直连地址"); return }
      if save({ $0.way = way }) { model.say("已选择" + label) }
    } label: {
      HStack(spacing: 10) {
        Circle().strokeBorder(on ? Theme.accent : Theme.textFaint, lineWidth: 2).frame(width: 18, height: 18)
          .background { if on { Circle().fill(Theme.accent) } }
        VStack(alignment: .leading, spacing: 2) {
          Text(label).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.text)
          Text(hint).font(.system(size: 12.5)).foregroundStyle(Theme.textDim)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.horizontal, 12).frame(minHeight: 48)
      .background(on ? Theme.accentBg : Theme.surface, in: RoundedRectangle(cornerRadius: 8))
      .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Theme.accent : Theme.border, lineWidth: Theme.hairline) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label + "连接").accessibilityHint(hint).accessibilityAddTraits(on ? [.isSelected] : [])
  }

  private func add() {
    let text = address.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return }
    guard !text.contains(where: \.isWhitespace), let (name, port) = Computers.address(text) else { refusal = Refusal(title: "地址无效", message: "请输入 IP 或主机名，例如 studio.local:4343。"); return }
    guard paired.host.addrs.count < 64 else { return model.say("地址太多了，请先删掉不用的") }
    guard save({ value in
      if !value.host.addrs.contains(name) { value.host.addrs.append(name) }
      if let port { value.host.port = port }
    }) else { return }
    address = ""; model.say("已添加 " + name)
    self.port = String(paired.host.port)
  }
  private func savePort() {
    guard let value = UInt16(port.trimmingCharacters(in: .whitespaces)), value > 0 else { refusal = Refusal(title: "端口无效", message: "应为 1–65535 的整数。"); return }
    if save({ $0.host.port = value }) { model.say("端口已保存") }
  }
  private func saveRelay() {
    let text = relay.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { refusal = Refusal(title: "中继 URL 不能为空"); return }
    // Only an encrypted relay, or one on this device while developing, as the pairing code itself demands.
    guard RemoteHost.relayAddress(text) != nil else {
      refusal = Refusal(title: "中继 URL 无效", message: "中继地址必须以 wss:// 开头。"); return
    }
    if save({ $0.host.relay?.url = text }) { model.say("中继 URL 已保存") }
  }
  private func save(_ change: (inout PairedComputer) -> Void) -> Bool {
    do {
      try model.computers.change(computer.id, change)
      model.sync()
      return true
    } catch {
      refusal = Refusal(title: "未能保存连接设置", message: Words.error(error))
      return false
    }
  }
}
