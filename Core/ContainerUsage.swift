import Foundation

struct ContainerRecord: Codable, Sendable {
  let id: String?
  let ms: Double
  let model: String
  let portkey: Bool
  let cost: Double?
  let credits: Double?
  let input: Int
  let output: Int
  let read: Int
  let write: Int

  var timestamp: Date { Date(timeIntervalSince1970: ms / 1000) }
}

struct ContainerTurn: Codable, Sendable {
  struct Signal: Codable, Sendable {
    let name: String
    let path: String?
    let review: Bool
  }
  let session: String?
  let project: String?
  let plan: Bool?
  let tools: [Signal]
  var records: [ContainerRecord]
}

struct ContainerFile: Codable, Sendable {
  let source: SessionSource
  var turns: [ContainerTurn]
  var parents: [String: String]
}

// A file is the unit of replacement. A resumed session can change its last turn.
struct ContainerCache: Codable, Sendable {
  var files: [String: ContainerFile] = [:]
  var containerID: String?
  var checkpoint: Int64 = 0
  var project: String?
  var lastSync: Date?
  var lastFullSync: Date?
  var cycle: Date?

  // A replacement database can use the same path after a rebuild. Keep older messages
  // that no longer exist on disk, but prefer the latest version of every repeated ID.
  mutating func merge(_ updates: [String: ContainerFile]) {
    files.merge(updates) { previous, current in
      guard previous.source == .opencode, current.source == .opencode else { return current }
      let received = Set(current.turns.flatMap { $0.records.compactMap(\.id) })
      var merged = current
      merged.parents.merge(previous.parents) { latest, _ in latest }
      for var turn in previous.turns {
        turn.records.removeAll { record in record.id.map(received.contains) ?? true }
        if !turn.records.isEmpty { merged.turns.append(turn) }
      }
      return merged
    }
  }

  mutating func trim(since start: Date) {
    for key in Array(files.keys) {
      guard var file = files.removeValue(forKey: key) else { continue }
      for i in file.turns.indices where file.turns[i].records.contains(where: { $0.timestamp < start }) {
        file.turns[i].records.removeAll { $0.timestamp < start }
      }
      file.turns.removeAll { $0.records.isEmpty }
      if !file.turns.isEmpty { files[key] = file }
    }
  }
}

struct SessionIDs {
  var pi = Set<String>()
  var copilot = Set<String>()
  var openCode = Set<String>()

  mutating func insert(_ id: String, source: SessionSource) -> Bool {
    switch source {
    case .pi, .omp: pi.insert(id).inserted
    case .copilotCli, .copilotApp: copilot.insert(id).inserted
    case .opencode: openCode.insert(id).inserted
    }
  }
}

struct SessionData {
  var turns: [Turn] = []
  var portkey: [PortkeyRecord] = []
  var parents: [String: String] = [:]

  mutating func append(_ other: Self) {
    turns += other.turns
    portkey += other.portkey
    parents.merge(other.parents) { first, _ in first }
  }

  func credits(prices: [String: ModelPrice], cycleStart: Date, now: Date, warning: String? = nil) -> SessionCredits {
    SessionCredits.aggregate(
      turns: turns, prices: prices, openCodeParents: parents, portkeyRecords: portkey,
      cycleStart: cycleStart, now: now, warning: warning
    )
  }
}

public struct ContainerUsage: Sendable {
  public let id: String
  let project: String
  let cache: ContainerCache

  func sessions(since start: Date, split: Date, seen: inout SessionIDs) -> SessionData {
    var data = SessionData()
    let files = cache.files.sorted {
      if $0.value.source == $1.value.source { return $0.key < $1.key }
      if $0.value.source == .pi { return true }
      if $1.value.source == .pi { return false }
      return $0.value.source.rawValue < $1.value.source.rawValue
    }
    for (_, file) in files {
      data.parents.merge(file.parents) { first, _ in first }
      for row in file.turns {
        guard let first = row.records.first else { continue }
        let name = row.project.flatMap { ["", "workspace", "workspaces", "app"].contains($0) ? nil : $0 } ?? project
        let tools = row.tools.map {
          ToolCall(name: $0.name, filePath: $0.path, command: $0.review ? TaskCategorizer.reviewCommands.first : nil)
        }
        var turn = Turn(
          timestamp: first.timestamp, source: file.source, agent: row.plan == true ? "plan" : nil, toolCalls: tools,
          sessionId: row.session, projectRoot: "/" + name, parentSessionId: row.session.flatMap { file.parents[$0] }
        )
        var portkey: [PortkeyRecord] = []
        for record in row.records {
          guard record.timestamp >= start,
            [record.input, record.output, record.read, record.write].allSatisfy({ (0...1_000_000_000).contains($0) }),
            (0...1_000_000_000).contains(record.cost ?? 0), (0...1_000_000_000).contains(record.credits ?? 0)
          else { continue }
          if let id = record.id, !seen.insert(id, source: file.source) { continue }
          let tokens = TokenUsage(input: record.input, cachedInput: record.read, cacheWrite: record.write, output: record.output)
          if record.portkey {
            let cost = PortkeyRecord.costUSD(stored: record.cost, tokenCount: tokens.promptTokens + tokens.output)
            portkey.append(PortkeyRecord(model: record.model, timestamp: record.timestamp, source: file.source, costUSD: cost, tokens: tokens))
          } else {
            turn.records.append(UsageRecord(model: record.model, timestamp: record.timestamp, tokens: tokens, billedCredits: record.credits))
          }
        }
        data.portkey += PortkeyRecord.categorized(portkey, turn: turn, splitAt: split)
        if !turn.records.isEmpty { data.turns.append(turn) }
      }
    }
    return data
  }
}
