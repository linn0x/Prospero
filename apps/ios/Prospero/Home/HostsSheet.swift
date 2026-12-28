import ProsperoKit
import SwiftUI

/// The paired computers: choose one, edit how it is reached, forget it, add another.
struct HostsSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var removing: PairedComputer?

  var body: some View {
    SheetScaffold(title: "已配对电脑") {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(model.computers.list) { paired in row(paired) }
        Rectangle().fill(Theme.border).frame(height: Theme.hairline).padding(.vertical, Theme.Space.xs)
        if let current = model.current {
          ActionRow(label: "账号与模型源", detail: "管理 Claude、Codex、Antigravity、Pi 登录态与 API 模型源", symbol: "command") {
            dismiss(); model.push(.accounts(host: current))
          }
        }
        ActionRow(label: "添加设备", detail: "扫描电脑上的 Prospero 配对二维码", symbol: "qrcode.viewfinder") {
          dismiss(); model.push(.pair(manual: false))
        }
      }
    }
    .alert("移除「\(removing?.host.name ?? "")」的配对？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { paired in
      Button("取消", role: .cancel) {}
      Button("删除", role: .destructive) { model.remove(paired.id); if model.computers.list.isEmpty { dismiss() } }
    } message: { _ in Text("凭证会从这台手机删除，再次使用需要重新扫码配对。") }
  }

  private func row(_ paired: PairedComputer) -> some View {
    let state = LinkState(model.links[paired.id]), selected = model.current == paired.id
    return HStack(spacing: 0) {
      Button {
        if UserDefaults.standard.object(forKey: "prospero.switchHaptics") as? Bool ?? true { Haptics.select() }
        model.current = paired.id
        dismiss()
      } label: {
        HStack(spacing: Theme.Space.md) {
          StatusDot(color: state.color)
          VStack(alignment: .leading, spacing: 2) {
            Text(paired.host.name).font(.system(size: 16.5, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
            Text(state.detail).font(Theme.meta).foregroundStyle(Theme.textFaint).lineLimit(1)
          }.frame(maxWidth: .infinity, alignment: .leading)
          if selected { Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(Theme.accent) }
        }
        .padding(.horizontal, Theme.Space.md).padding(.vertical, Theme.Space.sm).frame(minHeight: 52)
      }
      .buttonStyle(PressRow(radius: Theme.Radius.md))
      .accessibilityLabel("\(paired.host.name)，\(state.detail)").accessibilityAddTraits(selected ? [.isSelected] : [])
      Button { dismiss(); model.current = paired.id; model.push(.computer(host: paired.id)) } label: {
        Image(systemName: "pencil").font(.system(size: 17.5)).foregroundStyle(Theme.textDim).frame(width: 42, height: 42)
      }.buttonStyle(PressRow(radius: Theme.Radius.sm)).accessibilityLabel("编辑 \(paired.host.name)")
      Button { Haptics.warning(); removing = paired } label: {
        Image(systemName: "trash").font(.system(size: 17.5)).foregroundStyle(Theme.danger).frame(width: 42, height: 42)
      }.buttonStyle(PressRow(radius: Theme.Radius.sm)).accessibilityLabel("删除 \(paired.host.name)")
    }
    .padding(.trailing, 4)
    .background(selected ? Theme.accentBg : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
  }
}
