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

// CI instruments the same script and arguments these integration tests run locally.
// The isolated production container never needs a coverage dependency.
private func runCollector(home: URL, arguments: [String]) async throws -> GhRunner.Output {
  var python = "/usr/bin/python3"
  var args = arguments
  var environment = ["HOME": home.path]
  if let executable = ProcessInfo.processInfo.environment["RUNWAY_COVERAGE_PYTHON"] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let source = root.appending(path: "Core/container_usage.py")
    try #require(try String(contentsOf: source, encoding: .utf8) == args[3])
    python = executable
    args = ["-I", "-B", "-m", "coverage", "run", "--parallel-mode", "--include=\(source.path)", source.path] + args.dropFirst(4)
    environment["COVERAGE_FILE"] = root.appending(path: "build/.coverage").path
  }
  return try await GhRunner.run(path: python, arguments: args, readsStandardError: true, extraEnvironment: environment)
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
    let output = try await runCollector(home: home, arguments: Array(args.dropFirst(5)))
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
      containers: containers, paths: .init(
        pi: host ? pi : missing, openCode: host ? openCode : missing, omp: host ? omp : missing,
        copilot: host ? cli : missing, prices: missingPriceURL, portkeyPrices: missingPriceURL
      )
    )
  }
  let baseline = load(host: true, containers: [])
  for withHost in [false, true] {
    let combined = load(host: withHost, containers: [usage, usage])
    #expect(combined.byModel == baseline.byModel)
    #expect(combined.copilotTokens == TokenUsage(input: 120, cachedInput: 0, cacheWrite: 10, output: 20))
    #expect(combined.previousPortkey.tokens == baseline.previousPortkey.tokens)
    #expect(combined.previousPortkey.tokens.output > 0)
    #expect(combined.previousPortkey.estimatedCount > 0)
    #expect(combined.previousPortkey.recordedUSD != combined.previousPortkey.totalUSD)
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
  let checkpoint = Int64(Date.now.timeIntervalSince1970 * 1_000_000_000)
  let args = try DockerSync.collectorArguments(since: fixtureCycleStart, cycle: fixtureCycleStart, checkpoint: checkpoint)
  let output = try await runCollector(home: home, arguments: Array(args.dropFirst()))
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
  let output = try await runCollector(home: home, arguments: Array(args.dropFirst()))
  let json = try #require(JSONSerialization.jsonObject(with: output.standardOutput) as? [String: Any])
  #expect((json["files"] as? [String: Any])?.isEmpty == true)
  #expect((json["errors"] as? [String])?.isEmpty == true)
}

private func simulatedDocker(
  _ directory: URL, row: String = running, request: DockerRefresh = DockerRefresh(),
  collect: @escaping DockerSync.Run
) async -> DockerSync {
  await DockerSync.refresh(
    enabled: true, selected: selection, cycle: fixtureCycleStart, directory: directory, request: request
  ) { args in
    if args.first == "context" { return Data(socket.utf8) }
    if args.contains("ps") { return Data(row.utf8) }
    return try await collect(args)
  }
}

private let emptyDelta = Data(#"{"started":20000000000,"files":{},"errors":[]}"#.utf8)

@Test func dockerUsesTheLastRemoteUserFromEscapedDevcontainerMetadata() async throws {
  let directory = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: directory) }
  let label = "[\n{\"remoteUser\":\"node\"}, {\"remoteUser\":\"vscode\"}, {}]"
  let row = running + "\t" + String(decoding: try JSONEncoder().encode(label), as: UTF8.self)
  let result = await simulatedDocker(directory, row: row) { args in
    #expect(Array(args[2...6]) == ["exec", "--user", "vscode", containerID, "python3"])
    let config = try #require(JSONSerialization.jsonObject(with: Data(args.last!.utf8)) as? [String: Any])
    #expect(config["remoteUser"] as? Bool == true)
    return emptyDelta
  }
  #expect(result.environments.first?.lastSync != nil)
  let single = running + "\t" + #"{"remoteUser":"node"}"#
  #expect(DockerSync.discover(single, endpoint: socket).first?.remoteUser == "node")
  #expect(DockerSync.discover(running + "\t{}", endpoint: socket).first?.remoteUser == nil)
}

@Test func dockerRebuiltDatabaseRetainsMissingMessagesAndUpdatesSharedOnes() async throws {
  let directory = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: directory) }
  @Sendable func delta(_ rows: [(String, Int)]) throws -> Data {
    let records: [[String: Any]] = rows.map { id, output in
      ["id": id, "ms": 1791194400000, "model": "gpt-6-luna", "portkey": false,
       "input": 0, "output": output, "read": 0, "write": 0]
    }
    let file: [String: Any] = [
      "source": "opencode", "parents": [:], "turns": [["session": "s", "tools": [], "records": records]],
    ]
    return try JSONSerialization.data(withJSONObject: ["started": 20000000000, "errors": [], "files": ["db": file]])
  }
  _ = await simulatedDocker(directory) { _ in try delta([("a", 1), ("b", 2)]) }
  let replacement = running.replacingOccurrences(of: containerID, with: String(repeating: "b", count: 64))
  for checkpoint in ["0", "18000000000"] {
    let sync = await simulatedDocker(directory, row: replacement) { args in
      #expect(args[args.count - 2] == checkpoint)
      return try delta([("b", 3), ("c", 4)])
    }
    let turns = try #require(sync.usage.first?.cache.files["db"]?.turns)
    let records = turns.flatMap(\.records)
    #expect(records.map(\.output).sorted() == [1, 3, 4])
  }
}

@Test func dockerLateResultCannotRecreateCacheAfterDeselect() async throws {
  let directory = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: directory) }
  let request = DockerRefresh()
  let url = directory.appending(path: fixtureEnvironment.id + ".json")
  let unrelated = directory.appending(path: "other.json")
  try Data().write(to: unrelated)
  try request.save(ContainerCache(), to: url)
  #expect(DockerSync.clearUnselected(keeping: [fixtureEnvironment.id], directory: directory) == nil)
  #expect(FileManager.default.fileExists(atPath: url.path))
  let result = await simulatedDocker(directory, request: request) { _ in
    request.cancel()
    #expect(DockerSync.clearUnselected(keeping: [], directory: directory) == nil)
    return emptyDelta
  }
  try request.save(ContainerCache(), to: url)
  #expect(result.usage.isEmpty)
  #expect(!FileManager.default.fileExists(atPath: url.path))
  #expect(FileManager.default.fileExists(atPath: unrelated.path))
}

@Test func dockerBadFileDoesNotBlockHealthyFilesOrAdvanceCheckpoint() async throws {
  let directory = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: directory) }
  let result = await simulatedDocker(directory) { _ in
    Data(#"""
      {"started":20000000000,"errors":[],"files":{
        "broken":{"source":"pi","turns":[{"session":123}],"parents":{}},
        "good":{"source":"pi","turns":[{"tools":[],"records":[
          {"ms":1791194400000,"model":"gpt-6-luna","portkey":false,"input":1,"output":2,"read":0,"write":0}
        ]}],"parents":{}}
      }}
      """#.utf8)
  }
  #expect(result.environments.first?.issue == "Some sessions could not be read.")
  #expect(result.usage.first?.cache.files["good"]?.turns.first?.records.first?.output == 2)
  #expect(result.usage.first?.cache.checkpoint == 0)
}

@Test func dockerCollectorHandlesMalformedCountsAndFractionalTimestamps() async throws {
  let home = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: home) }
  let pi = home.appending(path: ".pi/agent/sessions")
  let cli = home.appending(path: ".copilot/session-state/test")
  for directory in [pi, cli] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
  let lines = #"""
    {"type":"session","id":42,"cwd":"/workspace"}
    {"type":"message","message":{"role":"assistant","provider":"github-copilot","model":"m","timestamp":1791194400000,"usage":{"output":"bad"}}}
    {"type":"message","message":{"role":"assistant","provider":"github-copilot","model":"m","timestamp":1791194400001,"usage":{"output":5},"content":[{"type":"toolCall","name":"edit","arguments":{"input":"[a#123]"}}]}}
    """#
  try Data(lines.utf8).write(to: pi.appending(path: "bad.jsonl"))
  try Data("client_name: github/cli".utf8).write(to: cli.appending(path: "workspace.yaml"))
  let events = #"""
    {"type":"user.message"}
    {"type":"assistant.message","data":{"toolRequests":[{"name":"apply_patch","toolCallId":"id"}]}}
    {"type":"tool.execution_complete","data":{"toolCallId":"id","fileEdits":[{"path":"secret-name"}]}}
    {"type":"session.usage_record","timestamp":"2026-10-05T00:00:00.1234567Z","data":{"usage":{"provider":{"id":"copilot"},"isByok":false,"model":"m","outputTokens":12}}}
    """#
  try Data(events.utf8).write(to: cli.appending(path: "events.jsonl"))
  let result = await simulatedDocker(home.appending(path: "cache")) { args in
    let output = try await runCollector(home: home, arguments: Array(args.dropFirst(5)))
    #expect(!String(decoding: output.standardOutput, as: UTF8.self).contains("secret-name"))
    return output.standardOutput
  }
  let usage = try #require(result.usage.first)
  var seen = SessionIDs()
  let turns = usage.sessions(since: fixtureCycleStart, split: fixtureCycleStart, seen: &seen).turns
  #expect(turns.flatMap(\.records).map(\.tokens.output).sorted() == [5, 12])
  #expect(turns.map(TaskCategorizer.category) == [.implementation, .implementation])
}

@Test func dockerHandlesMissingCycleAndUnwritableSnapshot() async throws {
  let directory = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: directory) }
  let discovery = await DockerSync.refresh(enabled: true, selected: selection, cycle: nil, directory: directory) { args in
    #expect(!args.contains("exec"))
    return Data((args.first == "context" ? socket : running).utf8)
  }
  #expect(discovery.environments.first?.running == true)
  #expect(discovery.usage.isEmpty)
  let file = directory.appending(path: "file")
  try Data().write(to: file)
  let result = await simulatedDocker(file) { _ in emptyDelta }
  #expect(result.environments.first?.issue == "Could not save usage for offline access.")
}

@Test func dockerSharedFilesWithoutRequestIDsCountDistinctLinesOnce() async throws {
  let home = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: home) }
  let pi = home.appending(path: ".pi/agent/sessions")
  let cli = home.appending(path: ".copilot/session-state")
  let folder = cli.appending(path: "shared")
  for directory in [pi, folder] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
  let assistant = #"{"type":"message","message":{"role":"assistant","provider":"github-copilot","model":"m","timestamp":1791194400000,"usage":{"output":3}}}"#
  let events = #"{"type":"session.usage_record","timestamp":"2026-10-05T00:00:00Z","data":{"usage":{"provider":{"id":"copilot"},"isByok":false,"model":"m","outputTokens":12}}}"#
  let lines = [#"{"type":"session","id":"shared"}"#, assistant, "", assistant].joined(separator: "\n")
  try Data(lines.utf8).write(to: pi.appending(path: "shared.jsonl"))
  try Data("client_name: github/cli".utf8).write(to: folder.appending(path: "workspace.yaml"))
  try Data(events.utf8).write(to: folder.appending(path: "events.jsonl"))
  let sync = try await collect(home: home)
  let usage = try #require(sync.usage.first)
  var seen = SessionIDs()
  let data = usage.sessions(since: fixtureCycleStart, split: fixtureCycleStart, seen: &seen)
  #expect(data.turns.flatMap(\.records).map(\.tokens.output).sorted() == [3, 3, 12])
  var portkey: [PortkeyRecord] = []
  let piHost = PiSessionParser.turns(
    inDirectory: pi, source: .pi, since: fixtureCycleStart, seenResponseIds: &seen.pi, portkeyRecords: &portkey)
  let cliHost = CopilotSessionParser.turns(inDirectory: cli, since: fixtureCycleStart, seenUsageIds: &seen.copilot)
  #expect(piHost.turns.isEmpty)
  #expect(cliHost.turns.isEmpty)
}

@Test func dockerCheckpointUsesEarlierClockAndRecoversAfterClockRollback() async throws {
  let home = try temporaryFolder()
  defer { try? FileManager.default.removeItem(at: home) }
  let result = await simulatedDocker(home) { _ in
    Data(#"{"started":8999999999999999999,"files":{},"errors":[]}"#.utf8)
  }
  let checkpoint = try #require(result.usage.first?.cache.checkpoint)
  #expect(checkpoint <= Int64(Date.now.timeIntervalSince1970 * 1_000_000_000) - 2_000_000_000)
  try install(fixturesDirectory.appending(path: "pi/sessions"), at: home.appending(path: ".pi/agent/sessions"))
  let args = try DockerSync.collectorArguments(since: fixtureCycleStart, cycle: fixtureCycleStart, checkpoint: Int64.max)
  let output = try await runCollector(home: home, arguments: Array(args.dropFirst()))
  let json = try #require(JSONSerialization.jsonObject(with: output.standardOutput) as? [String: Any])
  #expect((json["files"] as? [String: Any])?.isEmpty == false)
}
