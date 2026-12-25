import ProsperoKit
import SwiftUI

/// Asks for a secret. It goes to the computer and is never shown again.
struct KeyPrompt: Identifiable {
  var id = UUID()
  var title: String
  var message = ""
  /// When set, the secret is also given a name, and this is the suggestion.
  var name: String?
  var action = "安全保存"
  /// Returns what is wrong, or nil when it was taken.
  var done: @MainActor (_ name: String, _ secret: String) async -> String?
}

enum Secrets {
  /// What the computer would refuse, without sending it.
  static func problem(_ secret: String) -> String? {
    if secret.isEmpty { return "请粘贴凭据" }
    if secret.count > 8192 || secret.contains(where: { $0.isNewline || $0 == "\0" }) { return "凭据格式不正确" }
    return nil
  }
}

struct KeySheet: View {
  var prompt: KeyPrompt
  @State private var name = ""
  @State private var secret = ""
  @State private var problem: String?
  @State private var busy = false
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool

  var body: some View {
    NavigationStack {
      Form {
        Section {
          if prompt.name != nil { TextField("名称", text: $name).autocorrectionDisabled() }
          SecureField("粘贴到这里", text: $secret).focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.done).onSubmit(finish)
        } footer: {
          if let problem { Text(problem).foregroundStyle(.red) } else if !prompt.message.isEmpty { Text(prompt.message) }
        }
      }
      .navigationTitle(prompt.title).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { if busy { ProgressView() } else { Button(prompt.action, action: finish) } }
      }
    }
    .presentationDetents([.height(prompt.name == nil ? 240 : 290)])
    .onAppear { name = prompt.name ?? ""; focused = true }
  }

  private func finish() {
    let value = secret.trimmingCharacters(in: .whitespacesAndNewlines)
    if let wrong = Secrets.problem(value) { problem = wrong; return }
    busy = true
    Task {
      problem = await prompt.done(name.trimmingCharacters(in: .whitespaces), value)
      busy = false
      if problem == nil { secret = ""; dismiss() }
    }
  }
}

/// A new model source: a name, an address and its first key. Models are added afterwards.
struct SourceCreator: View {
  var store: AccountsStore
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var kind = APIProtocol.responses
  @State private var address = APIProtocol.responses.address
  @State private var secret = ""
  @State private var problem: String?
  @State private var busy = false
  // The same for every try, so that a repeated request makes one source.
  @State private var operation = UUID().uuidString.lowercased()

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("名称，例如 OpenRouter", text: $name).autocorrectionDisabled()
          Picker("接口协议", selection: $kind) { ForEach(APIProtocol.allCases, id: \.self) { Text($0.name).tag($0) } }
          TextField("API 地址", text: $address).keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
        } footer: {
          Text(kind == .anthropic ? "输入 API 根地址，例如 https://api.anthropic.com，不要包含 /v1/messages。" : "输入 API 前缀，例如 https://gateway.example.com/v1。")
        }
        Section {
          SecureField("API Key", text: $secret).autocorrectionDisabled().textInputAutocapitalization(.never)
        } footer: {
          if let problem { Text(problem).foregroundStyle(.red) } else { Text("API Key 经配对加密通道写入电脑安全存储，之后不会再显示。") }
        }
      }
      .navigationTitle("添加模型源").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { if busy { ProgressView() } else { Button("创建", action: create) } }
      }
      // The suggested address follows the protocol until the user writes their own.
      .onChange(of: kind) { old, new in if address.isEmpty || address == old.address { address = new.address } }
    }
    .presentationDetents([.medium, .large])
  }

  private func create() {
    let name = name.trimmingCharacters(in: .whitespaces), address = address.trimmingCharacters(in: .whitespaces), value = secret.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.count <= 80 else { problem = "名称需要 1 到 80 个字符"; return }
    guard ModelSource.Endpoint.accepts(address) else { problem = "请输入完整的 http(s):// API 地址"; return }
    if let wrong = Secrets.problem(value) { problem = wrong; return }
    busy = true
    Task {
      defer { busy = false }
      do {
        try await store.change(.create(operation: operation, name: name, endpoints: [.init(protocol: kind, baseUrl: address)], keyName: "默认 Key", key: value, routes: []))
        secret = ""
        Haptics.success(); model.say("已添加，接着添加模型")
        dismiss()
      } catch { problem = Words.error(error) }
    }
  }
}

/// The address, model and key of an API profile made before there were model sources.
struct LegacyEditor: View {
  var store: AccountsStore
  var account: Account
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var address = ""
  @State private var name = ""
  @State private var secret = ""
  @State private var problem: String?
  @State private var busy = false

  private var kind: APIProtocol {
    if let known = account.apiProfile?.protocol.flatMap(APIProtocol.init) { return known }
    return account.agent.rawValue == "claude" ? .anthropic : ["opencode", "agy"].contains(account.agent.rawValue) ? .chat : .responses
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          LabeledContent("接口协议", value: kind.name)
          TextField("API 地址", text: $address).keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
          TextField("默认模型 ID", text: $name).autocorrectionDisabled().textInputAutocapitalization(.never)
        }
        Section {
          SecureField("API Key（可选）", text: $secret).autocorrectionDisabled().textInputAutocapitalization(.never)
        } footer: {
          if let problem { Text(problem).foregroundStyle(.red) } else { Text("留空会保留现有 Key；新 Key 仅写入电脑端安全存储。") }
        }
      }
      .navigationTitle(account.name).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) { if busy { ProgressView() } else { Button("保存", action: save) } }
      }
    }
    .presentationDetents([.medium, .large])
    .onAppear { address = account.apiProfile?.baseUrl ?? ""; name = account.apiProfile?.model ?? "" }
  }

  private func save() {
    let address = address.trimmingCharacters(in: .whitespaces), name = name.trimmingCharacters(in: .whitespaces), value = secret.trimmingCharacters(in: .whitespacesAndNewlines)
    guard ModelSource.Endpoint.accepts(address) else { problem = "请输入完整的 http(s):// API 地址"; return }
    guard !name.isEmpty, name.count <= 300 else { problem = "模型 ID 格式不正确"; return }
    if !value.isEmpty, let wrong = Secrets.problem(value) { problem = wrong; return }
    busy = true
    Task {
      defer { busy = false }
      do {
        try await store.account("agent.account.api.configure", ["accountId": .string(account.id), "provider": kind == .anthropic ? "anthropic_compatible" : "openai_compatible", "protocol": .string(kind.rawValue),
          "baseUrl": .string(address), "model": .string(name), "apiKey": value.isEmpty ? nil : .string(value)])
        secret = ""
        Haptics.success(); model.say("配置已保存")
        dismiss()
      } catch { problem = Words.error(error) }
    }
  }
}

/// Old API profiles with the same address, each group to become one model source.
struct MigrationsSheet: View {
  var store: AccountsStore
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var groups: [SourceMigration]?
  @State private var skipped = 0
  @State private var problem: String?
  @State private var busy: String?

  var body: some View {
    NavigationStack {
      List {
        if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
        if let groups {
          Section {
            if groups.isEmpty { Text("没有可以归并的旧版 API Profile。").foregroundStyle(.secondary) }
            ForEach(groups) { group in
              HStack {
                VStack(alignment: .leading, spacing: 3) {
                  Text("\(group.name) · \(group.protocol.name)").lineLimit(1)
                  Text("\(group.baseUrl) · \(group.accounts.count) 个 Profile").font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if busy == group.id { ProgressView() } else { Button("归并") { merge(group) }.buttonStyle(.glass).disabled(busy != nil) }
              }
            }
          } footer: { if skipped > 0 { Text("有 \(skipped) 个 Profile 无法归并（配置不完整或正在使用）。") } }
        } else if problem == nil { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
      }
      .navigationTitle("整理旧版 API").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
    .presentationDetents([.medium, .large])
    .task {
      do { let found = try await store.computer.sources(.migrations); groups = found.migrations ?? []; skipped = found.skippedAccounts ?? 0 } catch { problem = Words.error(error) }
    }
  }

  private func merge(_ group: SourceMigration) {
    busy = group.id; problem = nil
    Task {
      defer { busy = nil }
      do {
        // Into a source of the same name when there is one, as a new one otherwise.
        try await store.change(.migrate(group, name: group.name, into: nil))
        if let next = try? await store.computer.account("agent.accounts.list").accounts { store.accounts = next }
        groups?.removeAll { $0.id == group.id }
        Haptics.success(); model.say("已归并至模型源「\(group.name)」")
      } catch { problem = Words.error(error) }
    }
  }
}
