import Foundation
import Testing
@testable import ProsperoKit

private func detail(_ posts: String, members: String = "[]", board: String = "null") throws -> SwarmDetail {
  try JSONDecoder().decode(SwarmDetail.self, from: Data("""
    {"swarm":{"id":"s","title":"T","goal":"G","workspace":"/w","status":"active","mode":"blackboard","coordinatorSessionId":"c","memberCount":1,"workingCount":0,"waitingCount":0,"postCount":1,"createdAt":1,"updatedAt":2},
     "overview":{"goalTitle":"","goalLine":"","tasks":{"a1":"api work by backend"},"threads":[{"id":"api","title":"API","goal":"","tasks":["a1"]}]},
     "channels":[{"name":"main","topic":"","archived":false}],"members":\(members),"posts":\(posts),"screenshots":[],"blackboard":\(board)}
    """.utf8))
}
private func post(_ seq: Int, _ author: String = "backend", _ kind: String = "post") -> String {
  #"{"seq":\#(seq),"channel":"main","author":"\#(author)","kind":"\#(kind)","body":"b\#(seq)","screenshots":[],"createdAt":1}"#
}
private func member(_ name: String, _ role: String = "worker", group: String? = nil, state: String = "waiting") -> String {
  #"{"name":"\#(name)","role":"\#(role)","sessionId":"\#(name)","agent":"claude","state":"\#(state)","groupName":\#(group.map { "\"\($0)\"" } ?? "null"),"workspaceMode":"inherit","workspacePath":"/w"}"#
}
private let board = #"{"origin":"o","goal":"g","config":{"paused":false,"maxConcurrency":3},"facts":[{"id":"f1","description":"d","creator":"c","createdAt":1},{"id":"f2","description":"d","creator":"c","createdAt":1}],"intents":[{"id":"i1","description":"d","kind":"explore","status":"concluded","creator":"c","from":["f1"],"toFactId":"f2"},{"id":"i2","description":"d","kind":"explore","status":"open","creator":"c","from":["f2"],"toFactId":"f1"}],"hints":[],"activeReason":null}"#

@Test func laterReadingsAddToASwarm() throws {
  let first = try detail("[\(post(1)),\(post(2))]", board: board), next = try detail("[\(post(2)),\(post(3))]")
  let both = first.updated(with: next)
  #expect(both.posts.map(\.seq) == [1, 2, 3])
  #expect(both.blackboard != nil)
}

@Test func rosterAndThreads() throws {
  let team = try detail("[\(post(1, "backend", "done"))]", members: "[\(member("ui", group: "web")),\(member("lead", "coordinator")),\(member("backend")),\(member("ux", group: "web")),\(member("back"))]")
  #expect(team.roster.map { $0.members.map(\.name) } == [["lead"], ["ui", "ux"], ["backend", "back"]])
  #expect(team.members(of: team.overview.threads[0]).map(\.name) == ["backend"])
  #expect(team.reports(of: team.overview.threads[0]).map(\.seq) == [1])
  var report = team.posts[0]
  report.body = "@coordinator [done] The **form** is ready.\n\n- more"
  #expect(report.summary == "The **form** is ready.")
}

@Test func swarmNamesAndMentions() throws {
  #expect(SwarmText.name(" Front End/UI! ") == "front-end-ui")
  #expect(SwarmText.name("前端") == "")
  #expect(!SwarmText.isFree("coordinator-2") && SwarmText.isFree("qa"))
  let team = try detail("[]", members: "[\(member("api")),\(member("ui")),\(member("old", state: "killed"))]")
  #expect(SwarmText.mention(in: "ask @u") == "u" && SwarmText.mention(in: "a@b") == nil && SwarmText.mention(in: "@api now") == nil)
  #expect(SwarmText.mentions("", in: team) == ["all", "api", "ui", "#main"])
  #expect(SwarmText.mentions("i", in: team) == ["api", "ui", "#main"])
}

@Test func graphEndsInACircle() throws {
  let graph = SwarmGraph(try #require(detail("[]", board: board).blackboard))
  #expect(graph.nodes.count == 4 && graph.edges.count == 4)
  #expect(Set(graph.nodes.map { "\($0.x),\($0.y)" }).count == 4)
}

@Test func swarmRequests() throws {
  let json = SwarmAction.add(name: "ui", brief: "b", SwarmRuntime(agent: "claude"), folder: "branch", fork: nil, copies: 3, tasks: [], channels: ["main"]).json("s")
  #expect(json["swarmId"]?.string == "s" && json["n"] == 3 && json["fork"] == nil && json["accountId"] == nil && json["workspace"]?.string == "branch")
  #expect(SwarmAction.conclude("i", nil).json("s")["forcePrompt"]?.bool == true)
}

/// Every request the app makes, answered by a real daemon with the fake agent.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PROSPERO_TEST_DAEMON"] != nil))
func swarmsOnARealDaemon() async throws {
  let home = FileManager.default.temporaryDirectory.appendingPathComponent("prospero-kit-\(UUID().uuidString)"), project = home.appendingPathComponent("project")
  try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
  let daemon = Process()
  daemon.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROSPERO_TEST_DAEMON"]!)
  daemon.arguments = ["serve", "--data-dir", home.appendingPathComponent("daemon").path]
  daemon.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/opt/homebrew/bin", "PROSPERO_CLAUDE_BIN": URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../perf/fake-claude.py").standardized.path]
  daemon.standardOutput = FileHandle.nullDevice; daemon.standardError = FileHandle.nullDevice
  try daemon.run()
  defer { daemon.terminate(); daemon.waitUntilExit(); try? FileManager.default.removeItem(at: home) }
  func until<T>(_ what: String, _ read: () async throws -> T?) async throws -> T {
    for _ in 0..<300 { if let found = try? await read() { return found }; try await Task.sleep(for: .milliseconds(100)) }
    Issue.record("timed out: \(what)"); throw CancellationError()
  }
  let client = try await until("the daemon") { () -> DaemonClient? in guard let end = DaemonEndpoint.read(home: home) else { return nil }; let c = DaemonClient(end); _ = try await c.health(); return c }
  let claude = SwarmRuntime(agent: "claude")

  let team = try #require(await client.swarm(.create(goal: "目标", title: "Team", workspace: project.path, claude, prompt: "", monitored: true)).swarm), id = team.swarm.id
  #expect(team.members.map(\.isCoordinator) == [true] && team.swarm.sessionIds == [team.members[0].sessionId])
  #expect(SwarmText.isMember(try await client.session(team.members[0].sessionId).title))
  try await client.swarm(.rename("新名字"), id)
  try await client.swarm(.addChannel("ui", topic: "界面"), id)
  let added = try #require(await client.swarm(.add(name: "api", brief: "b", claude, folder: "inherit", fork: nil, copies: 2, tasks: [], channels: ["main", "ui"]), id).swarm)
  #expect(added.members.count == 3 && added.swarm.title == "新名字" && added.channels.map(\.name).contains("ui"))
  let helper = added.members[1].name, last = added.posts.last?.seq
  try await client.swarm(.post("@\(helper) 请保留旧地址，谢谢\nscreenshot: a.png | 图", channel: "ui"), id)
  let later = try await client.swarm(id, since: last)
  #expect(later.posts.contains { $0.text == "@\(helper) 请保留旧地址，谢谢" && $0.screenshots.count == 1 } && later.posts.allSatisfy { $0.seq > last ?? 0 })
  try await client.swarm(.model(member: helper, SwarmRuntime(agent: "claude", model: "opus"), reason: "r", force: true), id)
  #expect(try await client.swarm(.checkStall, id).stall != nil)
  try await client.swarm(.kill(helper, discard: false), id)
  #expect(try await client.swarm(id, since: nil).members.first { $0.name == helper }?.isKilled == true)
  await #expect(throws: FeatureError.self) { try await client.swarm(.kill("coordinator", discard: false), id) }
  try await client.swarm(.archive, id)
  #expect(try await client.swarms().first?.isActive == false)
  try await client.swarm(.delete, id)
  #expect(try await client.swarms().isEmpty)

  let find = try #require(await client.swarm(.createBlackboard(goal: "g", title: "Find", workspace: project.path, claude, origin: "o", hint: "h", bootstrap: false, concurrency: 1, explorer: claude)).swarm), board = find.swarm.id
  try await client.swarm(.control("pause"), board)
  try await client.swarm(.hint("提示"), board)
  try await client.swarm(.intent(from: "f001", "one"), board)
  let mine = try #require(await client.swarm(board, since: nil).blackboard?.intents.first { $0.description == "one" })
  try await client.swarm(.conclude(mine.id, "done"), board)
  try await client.swarm(.intent(from: "f001", "two"), board)
  let two = try #require(await client.swarm(board, since: 9999).blackboard?.intents.first { $0.description == "two" })
  try await client.swarm(.abandon(two.id), board)
  let now = try #require(await client.swarm(board, since: 9999).blackboard)
  #expect(now.config.paused && now.hints.count == 2 && now.facts.contains { $0.description == "done" })
  try await client.swarm(.control("resume"), board)
  try await client.swarm(.control("trigger_reason"), board)
  try await client.swarm(.complete(facts: ["f001"], "answer"), board)
  try await client.swarm(.delete, board)
}

@Test func mentionsBecomeLinks() throws {
  let detail = try JSONDecoder().decode(SwarmDetail.self, from: Data("""
    {"swarm":{"id":"s","title":"t","goal":"g","workspace":"/w","status":"active","coordinatorSessionId":"c","memberCount":1,"workingCount":0,"waitingCount":0,"postCount":0,"createdAt":0,"updatedAt":0},
     "overview":{"goalTitle":"","goalLine":"","tasks":{},"threads":[]},"channels":[{"name":"main","topic":"","archived":false}],
     "members":[{"name":"ui","role":"worker","sessionId":"x","agent":"claude","state":"waiting","workspaceMode":"inherit","workspacePath":"/w"}],"posts":[],"screenshots":[]}
    """.utf8))
  let text = SwarmText.linked("@ui 请看 @#main，@all\n`@ui` a@ui.com\n```\n@ui\n```", in: detail)
  #expect(text == "[@ui](prospero-swarm:member/ui) 请看 [@#main](prospero-swarm:channel/main)，@all\n`@ui` a@ui.com\n```\n@ui\n```")
  #expect(SwarmText.target(of: "prospero-swarm:channel/main")! == (true, "main") && SwarmText.target(of: "https://a.b") == nil)
}
