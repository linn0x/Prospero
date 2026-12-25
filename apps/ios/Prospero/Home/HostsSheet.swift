import ProsperoKit
import SwiftUI

/// The paired computers: choose one, look at it, forget it, add another.
struct HostsSheet: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var removing: PairedComputer?

  var body: some View {
    NavigationStack {
      List {
        Section {
          ForEach(model.computers.list) { paired in
            let link = model.links[paired.id], state = LinkState(link)
            Button {
              Haptics.select()
              model.current = paired.id
              dismiss()
            } label: {
              HStack(spacing: 12) {
                Image(systemName: "desktopcomputer").font(.title3).foregroundStyle(.tint).frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                  Text(paired.host.name).font(.body.weight(.medium)).foregroundStyle(.primary)
                  HStack(spacing: 6) { Circle().fill(state.color).frame(width: 7, height: 7); Text(state.text) }.font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if model.current == paired.id { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
              }
            }
            .swipeActions(edge: .trailing) {
              Button("删除", systemImage: "trash", role: .destructive) { Haptics.warning(); removing = paired }.tint(.red)
              Button("详情", systemImage: "info.circle") { model.current = paired.id; model.tab = .sessions; model.open(.computer(host: paired.id)); dismiss() }
            }
          }
        } header: { Text("已配对电脑") }
        Section { Button { dismiss(); Task { try? await Task.sleep(for: .milliseconds(350)); model.sheet = .pair } } label: { Label("添加设备", systemImage: "plus") } }
      }
      .navigationTitle("电脑").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
      .confirmationDialog("删除“\(removing?.host.name ?? "")”？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
        Button("删除配对", role: .destructive) { if let removing { model.remove(removing.id) }; if model.computers.list.isEmpty { dismiss() } }
      } message: { Text("这台手机上的配对凭据会一并删除，之后需要重新扫码才能连接。") }
    }
    .presentationDetents([.medium, .large])
  }
}
