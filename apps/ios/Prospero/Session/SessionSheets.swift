import ProsperoKit
import SwiftUI

/// The bottom sheets of a session. One is up at a time; choosing something in one may put another in its place.
enum SessionSheet: Identifiable, Hashable {
  case menu, agent, usage, policy, yolo, kill, switcher
  case lifecycle(archive: Bool)
  case select(String)
  var id: Int { hashValue }
}

/// The reading size of every conversation: smaller, the size, larger, and a sentence at that size.
struct FontControl: View {
  @Binding var value: Double
  static let normal = Settings.chat, least = 12.0, most = 22.0

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("对话字体大小").font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.text)
        Spacer()
        Button { value = Self.normal } label: {
          Text("恢复默认").font(.system(size: 13.5)).foregroundStyle(value == Self.normal ? Theme.textFaint : Theme.accent).padding(.leading, 12).frame(minHeight: 44)
        }.buttonStyle(PressFade()).disabled(value == Self.normal).accessibilityLabel("恢复默认对话字号")
      }
      HStack(spacing: 0) {
        step("A−", 15, -1, off: value <= Self.least, label: "缩小对话字体")
        Text("\(Int(value))").font(.system(size: 16.5, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text).frame(maxWidth: .infinity).accessibilityLabel("对话字号 \(Int(value))")
        step("A+", 21, 1, off: value >= Self.most, label: "放大对话字体")
      }
      .background(Theme.bg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      Text("让每一段对话，都清晰易读。").font(.system(size: value)).lineHeight(.exact(points: (value * 1.5).rounded())).foregroundStyle(Theme.textDim)
      Text("应用于所有对话，自动保存。").font(.system(size: 12.5)).foregroundStyle(Theme.textFaint)
    }
    .padding(14)
  }

  private func step(_ title: String, _ size: Double, _ delta: Double, off: Bool, label: String) -> some View {
    Button { Haptics.select(); value = min(Self.most, max(Self.least, (value + delta).rounded())) } label: {
      Text(title).font(.system(size: size, weight: .semibold)).foregroundStyle(Theme.text).frame(maxWidth: .infinity, minHeight: 46)
    }
    .buttonStyle(PressRow(radius: 10)).disabled(off).opacity(off ? 0.35 : 1).accessibilityLabel(label)
  }
}

/// The other conversations of the computer: one tap goes there, in place of this one.
struct SessionSwitcher: View {
  var sessions: [WireSession]
  var current: String
  var open: (String) -> Void
  private static let states = ["starting": "启动中", "running": "运行中", "waiting_approval": "待审批", "waiting_input": "待回答", "idle": "空闲就绪", "completed": "运行完毕", "done": "会话结束", "died": "已退出"]

  var body: some View {
    SheetScaffold(title: "切换会话") {
      ForEach(sessions) { item in
        let selected = item.id == current
        Button { open(item.id) } label: {
          HStack(spacing: 10) {
            Circle().fill(Theme.status(item.status.rawValue)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
              Text(item.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
              Text([item.agent.rawValue, Self.states[item.status.rawValue] ?? item.status.rawValue, item.cwd].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 13)).foregroundStyle(Theme.textDim).lineLimit(1).truncationMode(.middle)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if selected { Text("当前").font(.system(size: 13)).foregroundStyle(Theme.textFaint) } else { Image(systemName: "chevron.right").font(.system(size: 14.5)).foregroundStyle(Theme.textFaint) }
          }.padding(.vertical, 11).padding(.horizontal, 12)
        }
        .buttonStyle(PressRow(radius: Theme.Radius.md, fill: selected ? Theme.surfaceRaised : .clear)).disabled(selected)
        .accessibilityLabel("打开会话 \(item.title)").accessibilityAddTraits(selected ? [.isSelected] : [])
      }
    }
  }
}

/// Stops a session and keeps its history, or takes an archived one up again.
struct LifecycleSheet: View {
  var computer: Computer
  var sid: String
  var archive: Bool
  var done: () -> Void
  @State private var busy = false
  @State private var problem: String?

  var body: some View {
    let session = computer.sessions[sid], terminal = session?.kind == .pty
    let title = terminal ? "继续终端" : "继续对话"
    let linked = session?.nativeSession?.nativeId != nil
    return SheetScaffold(title: archive ? "归档会话" : title) {
      Text(archive ? "停止当前执行并释放运行资源，保留历史、工作目录和文件改动。" : terminal && !linked ? "没有关联原生对话，将在原工作区重新启动终端，不会重发上次的指令。" : "使用原来的原生对话 ID 恢复上下文。不会自动重发上次中断的指令。")
        .font(.system(size: 15.5)).lineHeight(.exact(points: 22)).foregroundStyle(Theme.textDim).padding(.bottom, 12)
      if let problem { Text(problem).font(.system(size: 15.5)).foregroundStyle(Theme.warn).padding(.vertical, 12) }
      Button {
        busy = true; problem = nil
        Task {
          defer { busy = false }
          do { if archive { try await computer.archive(sid) } else { try await computer.resume(sid) }; done() } catch { problem = Words.error(error) }
        }
      } label: {
        HStack(spacing: 8) {
          if busy { ProgressView().tint(Theme.accent) }
          Text(busy ? "正在处理…" : archive ? "停止并归档" : title).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(Theme.accent)
        }
        .frame(maxWidth: .infinity, minHeight: 48).background(Theme.accentBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      }
      .buttonStyle(PressFade()).disabled(busy).opacity(busy ? 0.5 : 1).padding(.top, 12)
    }
    .interactiveDismissDisabled(busy)
  }
}

/// An answer as plain text in which a part is chosen and copied.
struct SelectionSheet: View {
  var source: String
  var size: Double
  var copy: (String, String) -> Void
  @State private var chosen = ""

  var body: some View {
    SheetScaffold(title: "选择复制") {
      Text("长按文字后拖动两端，只圈选需要的部分；选好后点“复制所选”。").font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(Theme.textDim).padding(.bottom, 10)
      SelectableText(text: source, size: size, chosen: $chosen)
        .frame(height: 300)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(Theme.border, lineWidth: Theme.hairline) }
        .accessibilityLabel("可选择的完整回复")
      HStack(spacing: 10) {
        Button { copy(chosen, "所选文字") } label: {
          Text(chosen.isEmpty ? "请先选择文字" : "复制所选（\(chosen.count) 字）").font(.system(size: 14.5, weight: .bold)).foregroundStyle(Theme.onAccent)
            .frame(maxWidth: .infinity, minHeight: 42).background(Theme.accent, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }.disabled(chosen.isEmpty).opacity(chosen.isEmpty ? 0.42 : 1)
        Button { copy(source, "完整回复") } label: {
          Text("复制全文").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Theme.textDim).padding(.horizontal, 14)
            .frame(minHeight: 42).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        }
      }.buttonStyle(PressFade(to: 0.72)).padding(.top, 12).padding(.bottom, 4)
    }
  }
}

/// Text that can be selected and not changed; it reports what is selected.
private struct SelectableText: UIViewRepresentable {
  var text: String
  var size: Double
  @Binding var chosen: String

  func makeCoordinator() -> Coordinator { Coordinator(chosen: $chosen) }
  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.isEditable = false
    view.isSelectable = true
    view.backgroundColor = .clear
    view.textContainerInset = UIEdgeInsets(top: 12, left: 8, bottom: 12, right: 8)
    view.delegate = context.coordinator
    return view
  }
  func updateUIView(_ view: UITextView, context: Context) {
    guard view.text != text else { return }
    let style = NSMutableParagraphStyle()
    style.minimumLineHeight = (size * 22 / 15).rounded(); style.maximumLineHeight = style.minimumLineHeight
    view.attributedText = NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: size), .foregroundColor: UIColor(Theme.text), .paragraphStyle: style])
    view.tintColor = UIColor(Theme.accent)
  }
  final class Coordinator: NSObject, UITextViewDelegate {
    var chosen: Binding<String>
    init(chosen: Binding<String>) { self.chosen = chosen }
    func textViewDidChangeSelection(_ view: UITextView) {
      let next = view.selectedTextRange.flatMap { view.text(in: $0) } ?? ""
      if next != chosen.wrappedValue { chosen.wrappedValue = next }
    }
  }
}

/// The model, how hard it thinks, and the mode, between two turns.
struct AgentSheet: View {
  var computer: Computer
  var sid: String
  /// What was last known of the session's controls, when its state came without them.
  var known: AgentControls?
  @State private var models: Computer.Models?
  @State private var modes: Computer.Modes?
  @State private var busy = false
  @State private var problem: String?

  var body: some View {
    let session = computer.sessions[sid], controls = session?.agentControls ?? known
    let allModes = modes?.modes ?? [], allModels = models?.models ?? []
    let mode = modes?.currentMode ?? controls?.currentMode, model = models?.currentModel ?? controls?.currentModel, effort = models?.currentEffort ?? controls?.currentEffort
    SheetScaffold(title: "Agent 设置") {
      if let problem {
        Text(problem).font(.system(size: 13.5)).foregroundStyle(Theme.danger).padding(10).frame(maxWidth: .infinity, alignment: .leading)
          .background(Theme.dangerBg, in: RoundedRectangle(cornerRadius: 9, style: .continuous)).padding(.bottom, 8)
      }
      if models == nil, modes == nil { ProgressView().tint(Theme.accent).frame(maxWidth: .infinity).padding(.vertical, 32) } else {
        if !allModes.isEmpty {
          section("工作模式") {
            HStack(alignment: .top, spacing: 8) {
              ForEach(allModes) { item in
                let on = mode == item.id
                Button { run { let done = try await computer.setMode(sid, item.id); modes?.currentMode = done.currentMode ?? item.id; return done } } label: {
                  VStack(alignment: .leading, spacing: 5) {
                    Text(item.label).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(on ? Theme.accent : Theme.text)
                    if let more = item.description, !more.isEmpty { Text(more).font(.system(size: 12)).lineSpacing(2).foregroundStyle(Theme.textFaint).multilineTextAlignment(.leading) }
                  }
                  .padding(10).frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
                  .card(11, fill: on ? Theme.accentBg : Theme.surfaceRaised, border: on ? Theme.accent : Theme.border)
                }.buttonStyle(PressFade(to: 0.68)).accessibilityAddTraits(on ? [.isSelected] : [])
              }
            }.fixedSize(horizontal: false, vertical: true)
          }
        }
        if !allModels.isEmpty {
          section("模型") {
            VStack(spacing: 6) {
              ForEach(allModels) { item in
                let on = model == item.id
                Button { choose(item.id, item.defaultEffort ?? item.supportedEfforts.first) } label: {
                  HStack(spacing: 9) {
                    VStack(alignment: .leading, spacing: 2) {
                      Text(item.label).font(.system(size: 14, weight: .semibold)).foregroundStyle(on ? Theme.accent : Theme.text)
                      if let more = item.description, !more.isEmpty { Text(more).font(.system(size: 12)).lineSpacing(2).foregroundStyle(Theme.textFaint).lineLimit(2).multilineTextAlignment(.leading) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if on { Image(systemName: "checkmark.circle.fill").font(.system(size: 14.5)).foregroundStyle(Theme.accent) }
                  }
                  .padding(.horizontal, 11).padding(.vertical, 8).frame(minHeight: 52)
                  .card(10, fill: on ? Theme.accentBg : Theme.surfaceRaised, border: on ? Theme.accentDim : Theme.border)
                }.buttonStyle(PressFade(to: 0.68)).accessibilityAddTraits(on ? [.isSelected] : [])
              }
            }
            let efforts = allModels.first { $0.id == model }?.supportedEfforts ?? []
            if !efforts.isEmpty, let model {
              Flow(spacing: 6) {
                Text("推理强度").font(.system(size: 12)).foregroundStyle(Theme.textFaint).padding(.trailing, 2).frame(minHeight: 44)
                ForEach(efforts, id: \.self) { item in
                  Button { choose(model, item) } label: {
                    Text(item).font(.system(size: 12, weight: .semibold)).foregroundStyle(effort == item ? Theme.accent : Theme.textDim)
                      .padding(.horizontal, 9).padding(.vertical, 6).frame(minWidth: 44, minHeight: 44)
                      .background(effort == item ? Theme.accentBg : Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                  }.buttonStyle(PressFade(to: 0.68)).accessibilityAddTraits(effort == item ? [.isSelected] : [])
                }
              }
            }
          }
        }
        if controls?.compact == true {
          let working = session.map { ["running", "starting", "waiting_approval", "waiting_input"].contains($0.status.rawValue) } ?? false
          section("上下文") {
            Button { run { try await computer.compact(sid) } } label: {
              VStack(alignment: .leading, spacing: 4) {
                Text("压缩当前上下文").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                Text("原生执行 /compact，不会把命令作为 Prompt 发给模型").font(.system(size: 12)).lineSpacing(2).foregroundStyle(Theme.textFaint)
              }
              .padding(11).frame(maxWidth: .infinity, alignment: .leading).background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }.buttonStyle(PressFade(to: 0.68)).disabled(working).opacity(working || busy ? 0.42 : 1)
          }
        }
        if busy { ProgressView().tint(Theme.accent).frame(maxWidth: .infinity).padding(.vertical, 8) }
      }
    }
    .disabled(busy)
    .task {
      async let a = try? computer.models(sid), b = try? computer.modes(sid)
      (models, modes) = await (a ?? Computer.Models(), b ?? Computer.Modes())
    }
  }

  private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(title).font(.system(size: 12.5, weight: .bold)).foregroundStyle(Theme.textDim)
      content()
    }.padding(.bottom, 18)
  }

  private func choose(_ model: String, _ effort: String?) {
    run { let done = try await computer.setModel(sid, model, effort: effort); models?.currentModel = done.currentModel ?? model; models?.currentEffort = done.currentEffort ?? effort; return done }
  }

  private func run(_ work: @escaping () async throws -> Computer.Controlled) {
    busy = true; problem = nil
    Task {
      defer { busy = false }
      do { let done = try await work(); if done.ok { Haptics.success() } else { problem = done.message ?? "没有成功" } }
      catch RemoteProblem.closed { problem = "已记下，下一轮开始时生效。" }
      catch { problem = Words.error(error) }
    }
  }
}

struct UsageSheet: View {
  var computer: Computer
  var sid: String?
  @State private var usage: WireUsage?
  @State private var problem: String?
  var body: some View {
    SheetScaffold(title: "用量与限流") {
      if let problem { SheetNote(text: problem).padding(.top, 14).padding(.bottom, 1) }
      else if let usage {
        if let plan = usage.subscription, !plan.isEmpty { SheetRow(label: "套餐", value: plan) }
        if let cost = usage.costUsd { SheetRow(label: "本会话花费", value: String(format: "$%.4f", cost)) }
        if let input = usage.inputTokens { SheetRow(label: "输入 token", value: input.formatted()) }
        if let output = usage.outputTokens { SheetRow(label: "输出 token", value: output.formatted()) }
        ForEach(usage.windows ?? [], id: \.label) { UsageBar(window: $0).padding(.vertical, 14) }
        if !usage.available || usage.windows?.isEmpty != false { SheetNote(text: usage.reason ?? "这个账号不适用套餐限流(API key / Bedrock / Vertex)。").padding(.top, 14).padding(.bottom, 1) }
      } else { ProgressView().tint(Theme.accent).frame(maxWidth: .infinity).padding(.vertical, 32) }
    }
    .task { do { usage = try await computer.usage(sid) } catch { problem = Words.error(error) } }
  }
}

/// One quota: what is left of it, as a number and a length, and when it starts again.
struct UsageBar: View {
  var window: UsageWindow
  var body: some View {
    let used = window.utilization > 1 ? window.utilization : window.utilization * 100, left = max(0, min(100, (100 - used).rounded()))
    let tint = left < 15 ? Theme.danger : left < 35 ? Theme.warn : Theme.accent
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(window.label).font(Theme.body).foregroundStyle(Theme.text)
        Spacer()
        Text("剩余 \(Int(left))%").font(.system(size: 16.5, weight: .semibold)).monospacedDigit().foregroundStyle(tint)
      }
      GeometryReader { box in
        Capsule().fill(Theme.surfaceRaised).overlay(alignment: .leading) { Capsule().fill(tint).frame(width: box.size.width * left / 100) }
      }.frame(height: 6)
      if let resets = window.resetsAt, !resets.isEmpty { Text(Self.reset(resets) + " 重置").font(Theme.meta).foregroundStyle(Theme.textFaint) }
    }
  }

  /// "14:30" today, "8/6 09:00" on another day.
  static func reset(_ iso: String) -> String {
    let plain = ISO8601DateFormatter(), fine = ISO8601DateFormatter()
    fine.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = plain.date(from: iso) ?? fine.date(from: iso) else { return iso }
    let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date), time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    return Calendar.current.isDateInToday(date) ? time : "\(parts.month ?? 0)/\(parts.day ?? 0) \(time)"
  }
}
