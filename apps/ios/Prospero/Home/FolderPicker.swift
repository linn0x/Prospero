import ProsperoKit
import SwiftUI

/// Walks the folders of a computer to choose one.
struct FolderPicker: View {
  var computer: Computer
  var action = "选择此文件夹"
  var chosen: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var place = RemotePlace()
  @State private var folder: RemoteFolder?
  @State private var problem: String?
  @State private var prompt: Prompt?

  var body: some View {
    NavigationStack {
      List {
        if let parent = place.parent {
          Button { go(parent) } label: { Label("上一级", systemImage: "arrow.turn.left.up") }
        }
        if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red); Button("重试") { go(place) } } }
        else if let folder {
          if folder.folders.isEmpty { Text("这里没有文件夹").foregroundStyle(.secondary) }
          ForEach(folder.folders, id: \.self) { name in
            Button { go(place.entering(name)) } label: { HStack { Label(name, systemImage: "folder").foregroundStyle(.primary); Spacer(); Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary) } }
          }
        } else { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
      }
      .navigationTitle(place.path.isEmpty ? (place.root == "home" ? "主目录" : place.root == "computer" ? "这台电脑" : place.root) : Words.name(place.path)).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button("主目录", systemImage: "house") { go(RemotePlace()) }
          Button("新建文件夹", systemImage: "folder.badge.plus") {
            prompt = Prompt(title: "新建文件夹", placeholder: "名称", action: "创建") { name in
              guard ProjectPath.accepts(name: name) else { return "这个名称不能用。" }
              do { try await computer.makeFolder(name, in: place); go(place.entering(name)); return nil } catch { return Words.error(error) }
            }
          }.disabled(place.root == "computer")
        }
        ToolbarItem(placement: .bottomBar) {
          Button { if let folder { chosen(folder.cwd); dismiss() } } label: { Text(action).frame(maxWidth: .infinity) }.buttonStyle(.glassProminent).disabled(folder == nil || place.root == "computer")
        }
      }
      .sheet(item: $prompt) { PromptSheet(prompt: $0) }
    }
    .task { go(place) }
  }

  private func go(_ next: RemotePlace) {
    place = next; folder = nil; problem = nil
    Task {
      do { let found = try await computer.folder(next); if place == next { folder = found } }
      catch RemoteProblem.cancelled {}
      catch { if place == next { problem = Words.error(error) } }
    }
  }
}
