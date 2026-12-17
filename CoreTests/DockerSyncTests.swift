@testable import Core
import Foundation
import Testing

private let socket = "unix:///tmp/runway-fixture.sock"
private let containerID = String(repeating: "a", count: 64)
private let running = "\(containerID)\tcup-web-1\trunning\tcup\tweb\t1\t\t"
private let fixtureEnvironment = DockerSync.discover(running, endpoint: socket)[0]
private let selection = [fixtureEnvironment.id: fixtureEnvironment.name]

private func temporaryFolder() throws -> URL {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  return folder
}

@Test func dockerSelectionFollowsRebuildsButNotOtherServicesOrDaemons() {
  let replacement = running.replacingOccurrences(of: containerID, with: String(repeating: "b", count: 64))
  #expect(DockerSync.discover(replacement, endpoint: socket).first?.id == fixtureEnvironment.id)
  #expect(DockerSync.discover(replacement, endpoint: "unix:///other").first?.id != fixtureEnvironment.id)
  let replica = running.replacingOccurrences(of: "cup", with: "infra-docker-example-2")
  #expect(DockerSync.discover(replica, endpoint: socket).first?.project == "example")
  let database = replacement.replacingOccurrences(of: "web", with: "postgres")
  #expect(DockerSync.discover(database, endpoint: socket).first?.id != fixtureEnvironment.id)
  #expect(DockerSync.discover("invalid", endpoint: socket).isEmpty)
}

@Test func dockerRejectsRemoteContextsAndDoesNotExecBeforeSelection() async throws {
  let folder = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: folder) }
  let remote = await DockerSync.refresh(enabled: true, selected: selection, cycle: fixtureCycleStart, directory: folder) { args in
    #expect(args.first == "context")
    return Data("ssh://remote".utf8)
  }
  #expect(remote.issue != nil)
  let local = await DockerSync.refresh(enabled: true, selected: [:], cycle: fixtureCycleStart, directory: folder) { args in
    #expect(!args.contains("exec"))
    return Data((args.first == "context" ? socket : running).utf8)
  }
  #expect(local.environments.count == 1)
  #expect(local.usage.isEmpty)
}

// Substitute only the Docker transport. Run the actual bundled collector in a disposable home directory.
private func collect(home: URL, cycle: Date = fixtureCycleStart, checkpoint: Int64? = nil) async throws -> DockerSync {
  let result = await DockerSync.refresh(
    enabled: true, selected: selection, cycle: cycle, directory: home.appending(path: "cache")
  ) { args in
    if args.first == "context" { return Data(socket.utf8) }
    #expect(Array(args.prefix(2)) == ["--host", socket])
    if args[2] == "ps" { return Data(running.utf8) }
    #expect(Array(args.prefix(5)) == ["--host", socket, "exec", containerID, "python3"])
    if let checkpoint { #expect(args[args.count - 2] == String(checkpoint)) }
    let output = try await GhRunner.run(
      path: "/usr/bin/python3", arguments: Array(args.dropFirst(5)), readsStandardError: true,
      extraEnvironment: ["HOME": home.path]
    )
    try #require(output.exitStatus == 0, "\(String(decoding: output.standardError, as: UTF8.self))")
    let json = String(decoding: output.standardOutput, as: UTF8.self)
    for excluded in ["Synthetic prompt", "Synthetic answer", "/p/a.swift", "gh pr view", "private-secret", "/Users/example"] {
      #expect(!json.contains(excluded))
    }
    return output.standardOutput
  }
  #expect(result.issue == nil)
  #expect(result.environments.first?.issue == nil)
  return result
}

private func install(_ source: URL, at destination: URL) throws {
  try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
  try FileManager.default.copyItem(at: source, to: destination)
}

@Test func containerAccountingMatchesHostAndDeduplicatesAcrossEnvironments() async throws {
  let home = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: home) }
  let pi = home.appending(path: ".pi/agent/sessions")
  let omp = home.appending(path: ".omp/agent/sessions")
  let openCode = home.appending(path: ".local/share/opencode")
  let cli = home.appending(path: ".copilot/session-state")
  let database = try makeOpenCodeDataDirectory(fixture: "turns/opencode-session-part.sql")
  defer { try? FileManager.default.removeItem(at: database) }
  try install(database, at: openCode)
  try install(fixturesDirectory.appending(path: "pi/sessions"), at: pi)
  try install(fixturesDirectory.appending(path: "portkey/pi"), at: pi.appending(path: "portkey"))
  try install(fixturesDirectory.appending(path: "portkey/omp"), at: omp)
  try install(copilotSyntheticDirectory, at: cli)
  let sync = try await collect(home: home, cycle: copilotCycleStart, checkpoint: 0)
  let usage = try #require(sync.usage.first)
  let missing = home.appending(path: "missing")
  var seen = SessionIDs()
  let sessions = usage.sessions(since: fixtureCycleStart, split: copilotCycleStart, seen: &seen)
  let actual = sessions.turns.filter { $0.source == .opencode }
  let expected = try OpenCodeSessionParser.turns(inDirectory: openCode, since: fixtureCycleStart)
  #expect(actual.flatMap(\.records) == expected.flatMap(\.records))
  #expect(actual.map(TaskCategorizer.category) == expected.map(TaskCategorizer.category))
  #expect(sessions.turns.filter { $0.source == .pi }.flatMap(\.records).count == 4)
  #expect(sessions.turns.first { $0.source == .copilotCli }?.records.first?.billedCredits == 2)
  #expect(Set(sessions.portkey.map(\.source)) == [.pi, .omp])
  func load(host: Bool, containers: [ContainerUsage]) -> SessionCredits {
    SessionCredits.load(
      since: copilotCycleStart, now: utcDate("2026-11-06T00:00:00Z"),
      piDirectory: host ? pi : missing, openCodeDirectory: host ? openCode : missing,
      ompDirectory: host ? omp : missing, copilotDirectory: host ? cli : missing,
      priceURL: missingPriceURL, containers: containers
    )
  }
  let baseline = load(host: true, containers: [])
  for withHost in [false, true] {
    let combined = load(host: withHost, containers: [usage, usage])
    #expect(combined.byModel == baseline.byModel)
    #expect(combined.copilotTokens == TokenUsage(input: 120, cachedInput: 0, cacheWrite: 10, output: 20))
    #expect(combined.previousPortkey.tokens == baseline.previousPortkey.tokens)
    #expect(combined.previousPortkey.tokens.output > 0)
    #expect(combined.byCategory == baseline.byCategory)
    #expect(combined.previousPortkey.requestCount == baseline.previousPortkey.requestCount)
    #expect(abs(combined.previousPortkey.totalUSD - baseline.previousPortkey.totalUSD) < 1e-8)
    #expect(abs(combined.previousByDay.map(\.credits).reduce(0, +) - baseline.previousByDay.map(\.credits).reduce(0, +)) < 1e-8)
  }
}

@Test func dockerCacheReplacesChangedTurnsSurvivesStopsAndClearsOnOptOut() async throws {
  let home = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: home) }
  let file = home.appending(path: ".pi/agent/sessions/one.jsonl")
  try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
  let line = #"""
    {"type":"session","id":"s","cwd":"/workspace"}
    {"type":"message","message":{"role":"assistant","provider":"github-copilot","model":"gpt-6-luna","timestamp":1791194400000,"responseId":"r1","usage":{"output":1},"content":[{"type":"toolCall","name":"bash","arguments":{"command":"gh pr view private-secret"}}]}}
    """#
  try Data(line.utf8).write(to: file)
  let first = try await collect(home: home)
  let checkpoint = try #require(first.usage.first?.cache.checkpoint)
  #expect(checkpoint > 0)
  let updated = line.replacingOccurrences(of: #""output":1"#, with: #""output":2"#)
  try Data(updated.utf8).write(to: file)
  _ = try await collect(home: home, checkpoint: checkpoint)
  let cache = home.appending(path: "cache")
  for state in ["exited", "running", "offline"] {
    let unavailable = await DockerSync.refresh(enabled: true, selected: selection, cycle: fixtureCycleStart, directory: cache) { args in
      if state == "offline" { throw CocoaError(.fileReadUnknown) }
      if args.first == "context" { return Data(socket.utf8) }
      if args.contains("exec") {
        #expect(state == "running")
        throw GhRunner.Failure.timedOut
      }
      return Data(running.replacingOccurrences(of: "running", with: state).utf8)
    }
    let usage = try #require(unavailable.usage.first)
    var seen = SessionIDs()
    let data = usage.sessions(since: fixtureCycleStart, split: fixtureCycleStart, seen: &seen)
    #expect(data.turns.flatMap(\.records).map(\.tokens.output) == [2])
    #expect(data.turns.map(TaskCategorizer.category) == [.review])
    #expect(data.turns.first?.projectRoot == "/cup")
  }
  let disabled = await DockerSync.refresh(enabled: false, selected: selection, cycle: fixtureCycleStart, directory: cache) { _ in
    Issue.record("Docker ran while disabled")
    return Data()
  }
  #expect(disabled.usage.isEmpty)
  #expect(try FileManager.default.contentsOfDirectory(atPath: cache.path).isEmpty)
}

@Test func dockerErrorInOneEnvironmentDoesNotPreventOthersFromSyncing() async throws {
  let home = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: home) }
  let otherID = String(repeating: "c", count: 64)
  let other = running.replacingOccurrences(of: "cup", with: "z-dev").replacingOccurrences(of: containerID, with: otherID)
  let list = running + "\n" + other
  let environments = DockerSync.discover(list, endpoint: socket)
  let selected = Dictionary(uniqueKeysWithValues: environments.map { ($0.id, $0.name) })
  let result = await DockerSync.refresh(enabled: true, selected: selected, cycle: fixtureCycleStart, directory: home) { args in
    if args.first == "context" { return Data(socket.utf8) }
    if args.contains("ps") { return Data(list.utf8) }
    if args.contains(containerID) { throw GhRunner.Failure.timedOut }
    #expect(args.contains(otherID))
    return Data(#"{"started":20000000000,"files":{},"errors":[]}"#.utf8)
  }
  #expect(result.environments.count == 2)
  #expect(result.environments.first?.issue != nil)
  #expect(result.environments.last?.lastSync != nil)
  #expect(result.environments.last?.issue == nil)
}

@Test func dockerIncrementalScanSkipsUnchangedFiles() async throws {
  let home = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: home) }
  try install(fixturesDirectory.appending(path: "pi/sessions"), at: home.appending(path: ".pi/agent/sessions"))
  let args = try DockerSync.collectorArguments(since: fixtureCycleStart, cycle: fixtureCycleStart, checkpoint: Int64.max)
  let output = try await GhRunner.run(
    path: "/usr/bin/python3", arguments: Array(args.dropFirst()), readsStandardError: false, extraEnvironment: ["HOME": home.path]
  )
  let json = try #require(JSONSerialization.jsonObject(with: output.standardOutput) as? [String: Any])
  #expect((json["files"] as? [String: Any])?.isEmpty == true)
}

// Opening a WAL database read only can create an empty WAL or touch its metadata.
@Test func dockerIncrementalScanIgnoresEmptyWALCreatedAfterCheckpoint() async throws {
  let home = try temporaryFolder()
  let database = try makeOpenCodeDataDirectory()
  defer {
    try? FileManager.default.removeItem(at: home)
    try? FileManager.default.removeItem(at: database)
  }
  let directory = home.appending(path: ".local/share/opencode")
  try install(database, at: directory)
  let checkpoint = Int64(Date.now.timeIntervalSince1970 * 1_000_000_000)
  let wal = directory.appending(path: "opencode.db-wal")
  try Data().write(to: wal)
  try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(1)], ofItemAtPath: wal.path)
  let args = try DockerSync.collectorArguments(since: fixtureCycleStart, cycle: fixtureCycleStart, checkpoint: checkpoint)
  let output = try await GhRunner.run(
    path: "/usr/bin/python3", arguments: Array(args.dropFirst()), readsStandardError: false, extraEnvironment: ["HOME": home.path]
  )
  let json = try #require(JSONSerialization.jsonObject(with: output.standardOutput) as? [String: Any])
  #expect((json["files"] as? [String: Any])?.isEmpty == true)
  #expect((json["errors"] as? [String])?.isEmpty == true)
}
