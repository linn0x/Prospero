import ProsperoKit
import SwiftUI

/// Walks the folders of a computer to choose one, laid out as the old app's workspace picker:
/// where you are with "home" and "up" beside it, the folders in one card, and the choice at the bottom.
struct FolderPicker: View {
  var computer: Computer
  var title = "选择工作区"
  var action = "选择当前文件夹"
  /// Offered when the folders cannot be read, to type the path instead.
  var typed: (() -> Void)?
  var chosen: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var place = RemotePlace()
  @State private var folder: RemoteFolder?
  @State private var problem: String?
  @State private var prompt: Prompt?

  private var loading: Bool { folder == nil && problem == nil }
  private var top: Bool { place.path.isEmpty && (place.root == "home" || place.root == "computer") }
  private var here: String {
    place.root == "computer" ? "此电脑" : place.root == "home" ? (place.path.isEmpty ? "~" : "~/" + place.path) : place.root + "\\" + place.path.replacingOccurrences(of: "/", with: "\\")
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("取消") { dismiss() }.font(.system(size: 16.5)).foregroundStyle(Theme.accent).frame(width: 64, alignment: .leading).buttonStyle(PressFade())
        Text(title).font(.system(size: 16.5, weight: .bold)).foregroundStyle(Theme.text).frame(maxWidth: .infinity)
        Button {
          prompt = Prompt(title: "新建文件夹", message: folder?.cwd ?? "", action: "创建并进入") { name in
            guard !name.isEmpty else { return "请输入文件夹名称" }
            guard ProjectPath.accepts(name: name) else { return "文件夹名称包含 Windows 不允许的字符" }
            guard name.count <= 255 else { return "文件夹名称过长" }
            do { try await computer.makeFolder(name, in: place); go(place.entering(name)); return nil } catch { return Words.error(error) }
          }
        } label: { Image(systemName: "plus").font(.system(size: 18)).foregroundStyle(Theme.accent).frame(width: 36, height: 36) }
          .buttonStyle(PressFade()).frame(width: 64, alignment: .trailing)
          .opacity(place.root == "computer" || folder == nil ? 0 : 1).disabled(place.root == "computer" || folder == nil)
          .accessibilityLabel("新建文件夹")
      }
      .padding(.horizontal, Theme.Space.lg).padding(.top, Theme.Space.md).padding(.bottom, Theme.Space.md).frame(minHeight: 58)
      Rectangle().fill(Theme.border).frame(height: Theme.hairline)

      HStack(spacing: Theme.Space.sm) {
        Image(systemName: "folder.fill").font(.system(size: 16.5)).foregroundStyle(Theme.accent)
          .frame(width: 38, height: 38).background(Theme.accentBg, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        VStack(alignment: .leading, spacing: 2) {
          Text("当前位置").font(Theme.meta).foregroundStyle(Theme.textDim)
          Text(here).font(.custom("Menlo", size: 16.5)).foregroundStyle(Theme.text).lineLimit(2)
        }.frame(maxWidth: .infinity, alignment: .leading)
        round("house.fill", "返回主目录", off: loading || place == RemotePlace()) { go(RemotePlace()) }
        round("arrow.up", "上一级目录", off: loading || top) { if let parent = place.parent { go(parent) } }
      }
      .padding(Theme.Space.md).frame(minHeight: 68)
      .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
      .padding(.horizontal, Theme.Space.lg).padding(.top, Theme.Space.lg).padding(.bottom, Theme.Space.md)

      ScrollView {
        if let problem {
          state {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 26)).foregroundStyle(Theme.warn)
            Text(problem).font(Theme.sub).lineSpacing(3).foregroundStyle(Theme.warn).multilineTextAlignment(.center)
            Button { go(place) } label: { Text("重新加载").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.accent).padding(.horizontal, Theme.Space.lg).padding(.vertical, 9) }
              .buttonStyle(PressRow(radius: 20, fill: Theme.surfaceRaised))
            if let typed {
              Button { dismiss(); typed() } label: { Text("手动输入完整路径").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.text).padding(.horizontal, Theme.Space.lg).frame(minHeight: 42) }
                .buttonStyle(PressRow(radius: Theme.Radius.sm, fill: Theme.surfaceRaised))
            }
          }
        } else if let folder {
          if folder.folders.isEmpty {
            state {
              Image(systemName: "folder.fill").font(.system(size: 26)).foregroundStyle(Theme.textFaint)
              Text("这个目录是空的").font(Theme.sub).foregroundStyle(Theme.textDim)
            }
          }
          LazyVStack(spacing: 0) {
            ForEach(Array(folder.folders.enumerated()), id: \.element) { index, name in
              if index > 0 { Rectangle().fill(Theme.border).frame(height: Theme.hairline).padding(.leading, 62) }
              Button { go(place.entering(name)) } label: {
                HStack(spacing: Theme.Space.md) {
                  Image(systemName: "folder.fill").font(.system(size: 16.5)).foregroundStyle(Theme.accent)
                    .frame(width: 38, height: 38).background(Theme.accentBg, in: RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                  VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(Theme.body).foregroundStyle(Theme.text).lineLimit(1)
                    Text("文件夹").font(Theme.meta).foregroundStyle(Theme.textFaint)
                  }.frame(maxWidth: .infinity, alignment: .leading)
                  Image(systemName: "chevron.right").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.textFaint)
                }
                .padding(.horizontal, Theme.Space.md).padding(.vertical, 9).frame(minHeight: 62)
              }
              .buttonStyle(PressRow()).accessibilityHint("打开这个文件夹")
            }
          }
        } else {
          state {
            ProgressView().tint(Theme.accent)
            Text("正在读取电脑上的目录…").font(Theme.sub).foregroundStyle(Theme.textDim)
          }
        }
      }
      .refreshable { go(place); try? await Task.sleep(for: .milliseconds(400)) }
      .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
      .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
      .padding(.horizontal, Theme.Space.lg)

      VStack(spacing: Theme.Space.sm) {
        Text(folder?.cwd ?? "文件仅作预览，只有文件夹可选择").font(Theme.meta).foregroundStyle(Theme.textFaint).lineLimit(1).truncationMode(.middle)
        let off = folder == nil || place.root == "computer"
        Button { if let folder { chosen(folder.cwd); dismiss() } } label: {
          Text(action).font(.system(size: 16.5, weight: .bold)).foregroundStyle(Theme.onAccent).frame(maxWidth: .infinity, minHeight: 50)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }
        .buttonStyle(PressFade(to: 0.82)).disabled(off).opacity(off ? 0.4 : 1)
      }
      .padding(.horizontal, Theme.Space.lg).padding(.top, Theme.Space.md).padding(.bottom, Theme.Space.sm)
    }
    .background(Theme.bg)
    .sheet(item: $prompt) { PromptSheet(prompt: $0) }
    .task { go(place) }
  }

  private func round(_ symbol: String, _ label: String, off: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: symbol).font(.system(size: 15.5)).foregroundStyle(off ? Theme.textFaint : Theme.textDim).frame(width: 38, height: 38) }
      .buttonStyle(PressRow(radius: 19, fill: Theme.surfaceRaised)).disabled(off).accessibilityLabel(label)
  }
  private func state<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    VStack(spacing: Theme.Space.md) { content() }.padding(Theme.Space.xl).frame(maxWidth: .infinity, minHeight: 220)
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
