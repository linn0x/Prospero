import ProsperoKit
import SwiftUI

/// Where models come from: subscriptions, which agents sign in to themselves, and
/// model sources, which are paid by use through an API. Shared by all windows.
@MainActor @Observable
final class Providers {
  private(set) var accounts: [Account]?
  private(set) var missingAgents = Set<String>()
  private(set) var sources: [ModelSource]?
  private(set) var usage: [Usage]?
  private(set) var usageFailed = false
  private(set) var problem: String?
  @ObservationIgnored private var usedAt = Date.distantPast
  @ObservationIgnored private var asking = false
  @ObservationIgnored private unowned let app: AppModel
  init(_ app: AppModel) { self.app = app }

  var subscriptions: [Account] { accounts?.subscriptions ?? [] }
  func usage(of account: Account) -> Usage? { usage?.first { $0.accountId == account.id } ?? usage?.first { $0.accountId == nil && $0.agent == account.agent } }

  /// Asks every agent for its state, which takes a moment.
  func readAccounts() async {
    guard let client = app.store.client else { return }
    do {
      let list = try await client.accountList(), found = list.accounts
      guard !Task.isCancelled else { return }
      if missingAgents != list.missingAgents { missingAgents = list.missingAgents }
      let state = { (all: [Account]?) in Set((all ?? []).filter(\.isSubscription).map { $0.id + $0.status }) }, moved = state(found) != state(accounts)
      if found != accounts { accounts = found }
      problem = nil
      if moved { Task { await readUsage(now: true) } }
    } catch { if !Task.isCancelled { problem = describe(error) } }
  }
  func readSources() async {
    guard let client = app.store.client else { return }
    do { accept(try await client.sources(.list)); problem = nil } catch { if !Task.isCancelled { problem = describe(error) } }
  }
  /// Providers limit how often this may be asked.
  func readUsage(now: Bool = false) async {
    guard let client = app.store.client, !asking, now || Date().timeIntervalSince(usedAt) > 60 else { return }
    asking = true
    if let found = try? await client.usage() { usage = found; usedAt = Date(); usageFailed = false } else { usageFailed = true }
    asking = false
  }

  @discardableResult
  func change(_ client: DaemonClient, _ action: SourceAction) async throws -> SourceResult {
    do {
      let result = try await client.sources(action)
      accept(result)
      return result
    } catch {
      // Someone else changed it: the next try starts from what is there now.
      if (error as? FeatureError)?.code == "conflict" { await readSources() }
      throw error
    }
  }
  private func accept(_ result: SourceResult) { if let next = result.sources, next != sources { sources = next } }
}

/// The daemon explains itself in Chinese; its codes are the same in every language.
func describe(_ error: any Error) -> String {
  switch error {
  case let error as FeatureError:
    let text: String = switch error.code {
    case "authentication": L("The provider refused the key.", "服务商拒绝了这个密钥，请检查 API Key。")
    case "network": L("The address could not be reached. Check it and your network.", "连接不上这个地址，请检查地址和网络。")
    case "timeout": L("The provider did not answer in time.", "服务商没有及时响应。")
    case "invalid_format": L("The answer is not a list of models. Check the address and protocol.", "返回的内容不是模型列表，请检查地址和协议。")
    case "empty_catalog": L("The provider returned no models. You can add one by hand.", "服务商没有返回模型，可以手动添加。")
    case "unsupported": L("The provider has no list of models. You can add them by hand.", "服务商不提供模型列表，可以手动添加。")
    case "limit_exceeded": L("The provider’s answer is too large.", "服务商返回的内容过多。")
    case "conflict": L("It was changed somewhere else. The latest version is loaded; try again.", "内容已在别处修改，现已载入最新版本，请重试。")
    case "in_use": L("Sessions use this, so it cannot be removed. You can turn it off instead.", "已有会话在用它，不能删除；可以改为停用。")
    case "not_found": L("It no longer exists.", "它已经不存在了。")
    case "invalid_request": L("Check the address and the other values.", "请检查地址和其他填写的内容。")
    case "forbidden": L("These settings cannot be edited.", "这份配置不允许编辑。")
    case "syntax": L("The text is not valid. Correct it and save again.", "配置语法有误，请修正后再保存。")
    case "invalid_config": L("It contains a field or value that is not supported.", "包含不支持的字段或值。")
    case "busy": L("The background service is busy. Try again in a moment.", "后台服务繁忙，请稍后重试。")
    case "storage": L("The background service could not read or save it.", "后台服务读取或保存失败。")
    case "no_session": L("Signing in did not start. Try again.", "没有打开登录终端，请重试。")
    case "missing_account": L("The model source returned no account. Refresh and try again.", "电脑没有返回模型源绑定的账号，请刷新后重试。")
    default: error.message
    }
    guard let line = error.line else { return text }
    return (error.column.map { L("Line \(line), column \($0): ", "第 \(line) 行第 \($0) 列：") } ?? L("Line \(line): ", "第 \(line) 行：")) + text
  case let error as ModelCapabilities.Problem:
    return switch error {
    case .tokens: L("Token limits are whole numbers from 1 to 100,000,000.", "Token 上限须为 1 到 100,000,000 的整数。")
    case .bothTokens: L("Chat Completions needs both token limits, or neither.", "Chat Completions 的两个 Token 上限须同时填写或同时留空。")
    case .output: L("The output limit cannot exceed the context window.", "输出上限不能大于上下文窗口。")
    case .effort: L("This protocol does not know one of the reasoning efforts.", "包含此协议不支持的推理强度。")
    case .noReasoning: L("A model without reasoning cannot have reasoning efforts.", "不支持推理的模型不能声明推理强度。")
    }
  case let error as EnvironmentText.BadLine: return L("Line \(error.line) is not NAME=value.", "第 \(error.line) 行不是 名称=值 的格式。")
  case let error as DaemonError where error.status == 409: return L("It is in use or was just changed. Try again when no session is running.", "正在被使用或刚被修改，请在相关会话结束后重试。")
  default: return error.localizedDescription
  }
}

/// A page within a page, with the way back.
struct SubPage<Content: View, Actions: View>: View {
  let title, back: String
  var about = ""
  let close: () -> Void
  @ViewBuilder let content: Content
  @ViewBuilder let actions: Actions
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button(action: close) { HStack(spacing: 4) { Image(nsImage: Icon.image("chevron-left", 14)); Text(back).font(.ui(size: 13)) }.foregroundStyle(Color(Theme.muted)).contentShape(Rectangle()) }
        .buttonStyle(.plain).padding(.bottom, 12).keyboardShortcut(.cancelAction).accessibilityLabel(L("Back to \(back)", "返回\(back)"))
      PageHeader(title: title, about: about) { actions }
      content
    }
  }
}

/// A menu behind three dots.
struct MoreMenu<Items: View>: View {
  let name: String
  @ViewBuilder let items: Items
  var body: some View {
    Menu { items } label: { Image(nsImage: Icon.image("ellipsis", 15)).foregroundStyle(Color(Theme.muted)).frame(width: 28, height: 28).contentShape(Rectangle()) }
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help(name).accessibilityLabel(name)
  }
}

struct Buttons: View {
  let save: String
  let ready: Bool
  let busy: Bool
  /// Not where Return belongs to a search field.
  var byReturn = true
  let cancel: () -> Void
  let done: () -> Void
  var body: some View {
    HStack(spacing: 8) {
      Spacer()
      if busy { ProgressView().controlSize(.small) }
      Button(L("Cancel", "取消"), action: cancel).buttonStyle(PillStyle())
      Button(save, action: done).buttonStyle(PillStyle(prominent: true)).keyboardShortcut(byReturn ? .defaultAction : nil).disabled(!ready || busy)
    }
  }
}
