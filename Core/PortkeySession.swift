import Foundation

public struct PortkeySession: Sendable {
  public let date: Date
  public let source: SessionSource
  public let model: String
  public let project: String
  public let task: TaskCategory
  public let requests: Int
  public let usd: Double

  private struct Key: Hashable {
    let source: SessionSource
    let id: String
  }

  // Keep records with no session ID in the spend totals, but never invent a session for them.
  static func top(records: [PortkeyRecord], openCodeParents: [String: String]) -> [PortkeySession] {
    let groups = Dictionary(grouping: records) { record -> Key? in
      guard let id = record.sessionId, !id.isEmpty else { return nil }
      let root = record.source == .opencode ? Credits.rootSessionId(of: id, parentBySession: openCodeParents) : id
      return Key(source: record.source, id: root)
    }
    let ranked = groups.compactMap { key, requests -> (key: Key, usd: Double)? in
      guard let key else { return nil }
      let usd = requests.reduce(0) { $0 + ($1.costUSD ?? 0) }
      return usd > 0 ? (key, usd) : nil
    }.sorted {
      let left = Credits.usdSortKey($0.usd)
      let right = Credits.usdSortKey($1.usd)
      if left != right { return left > right }
      return ($0.key.source.rawValue, $0.key.id) < ($1.key.source.rawValue, $1.key.id)
    }
    return ranked.prefix(SessionSpend.topCount).compactMap { key, usd in
      guard let requests = groups[key], let date = requests.map(\.timestamp).min(),
        let model = PortkeySpend(records: requests).byModel.first?.model,
        let task = CombinedTaskSpend.byCategory(copilot: [], portkeyRecords: requests).first?.category,
        let root = requests.first(where: { $0.sessionId == key.id }) ?? requests.min(by: { ($0.sessionId ?? "") < ($1.sessionId ?? "") })
      else { return nil }
      return PortkeySession(
        date: date, source: key.source, model: ModelDisplayName.portkeyName(for: model),
        project: ProjectName.of(directory: root.directory, projectRoot: root.projectRoot), task: task, requests: requests.count, usd: usd
      )
    }
  }
}
