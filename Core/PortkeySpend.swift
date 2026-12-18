import Foundation

// One assistant message sent through Portkey. Never a UsageRecord, never in Turn.records, never priced with PriceTable.
public struct PortkeyRecord: Equatable, Sendable {
  public let model: String
  public let timestamp: Date
  public let source: SessionSource
  // The cost the agent stored, in USD. nil when the message has none: the record is unpriced.
  public let costUSD: Double?
  public let tokens: TokenUsage
  // The TaskCategorizer category of the turn that holds the message, set by the parser when the turn ends.
  public internal(set) var category: TaskCategory
  // The folder and OpenCode project root of the turn that holds the message, as in Turn. Set with the category.
  public internal(set) var directory: String?
  public internal(set) var projectRoot: String?
  public internal(set) var sessionId: String?

  public init(
    model: String,
    timestamp: Date,
    source: SessionSource,
    costUSD: Double?,
    tokens: TokenUsage = .zero,
    category: TaskCategory = .uncategorized,
    directory: String? = nil,
    projectRoot: String? = nil,
    sessionId: String? = nil
  ) {
    self.model = model
    self.timestamp = timestamp
    self.source = source
    self.costUSD = costUSD
    self.tokens = tokens
    self.category = category
    self.directory = directory
    self.projectRoot = projectRoot
    self.sessionId = sessionId
  }

  // The records of one turn, each with the category and folders of that turn. A turn with Copilot records gets the same category
  // in Credits.byCategory. With splitAt, a record counts only the Copilot records on its side of splitAt, as
  // SessionCredits.aggregate does for a Pi turn that crosses the cycle start.
  static func categorized(_ records: [PortkeyRecord], turn: Turn, splitAt: Date? = nil) -> [PortkeyRecord] {
    var categoryBySide: [Bool: TaskCategory] = [:]
    return records.map { record in
      let isRecordAfterSplit = splitAt.map { record.timestamp >= $0 } ?? true
      let category = categoryBySide[isRecordAfterSplit] ?? {
        var cycleTurn = turn
        if let splitAt {
          cycleTurn.records = turn.records.filter { ($0.timestamp >= splitAt) == isRecordAfterSplit }
        }
        let sideCategory = TaskCategorizer.category(of: cycleTurn)
        categoryBySide[isRecordAfterSplit] = sideCategory
        return sideCategory
      }()
      var categorizedRecord = record
      categorizedRecord.category = category
      categorizedRecord.directory = turn.directory
      categorizedRecord.projectRoot = turn.projectRoot
      categorizedRecord.sessionId = turn.sessionId
      return categorizedRecord
    }
  }

  // Provider ids seen: "portkey" (Pi, omp) and "portkey-openai-compatible" (OpenCode). Users can rename them.
  static func isPortkey(provider: String) -> Bool {
    provider.range(of: "portkey", options: .caseInsensitive) != nil
  }

  // Agents write a cost of 0 when they have no price for the model. So a message with tokens and a cost of 0 or
  // less is unpriced (nil), the same as a message with no cost.
  static func costUSD(stored storedCostUSD: Double?, tokenCount: Int) -> Double? {
    guard let storedCostUSD, storedCostUSD > 0 || tokenCount == 0 else { return nil }
    return storedCostUSD
  }
}

public struct PortkeyModelSpend: Equatable, Sendable {
  public let model: String
  public let usd: Double
  public let requestCount: Int
}

public struct PortkeySourceSpend: Equatable, Sendable {
  public let source: SessionSource
  public let usd: Double
  public let requestCount: Int
}

public struct PortkeyModelSourceSpend: Equatable, Sendable {
  public let model: String
  public let source: SessionSource
  public let usd: Double
  public let requestCount: Int
}

// The Portkey records of one cycle. Amounts are USD, apart from Copilot credits. Unpriced records count as
// requests and add 0 USD.
public struct PortkeySpend: Equatable, Sendable {
  public let records: [PortkeyRecord]
  public let tokens: TokenUsage
  public let totalUSD: Double
  public let unpricedCount: Int
  // Highest spend first, then by id.
  public let byModel: [PortkeyModelSpend]
  // Highest spend first, then by source.
  public let bySource: [PortkeySourceSpend]
  // Cells of the model by agent table: models in byModel order, then highest spend first within a model.
  public let byModelAndSource: [PortkeyModelSourceSpend]

  public init(records: [PortkeyRecord]) {
    self.records = records
    tokens = records.reduce(.zero) { $0 + $1.tokens }
    totalUSD = Self.usd(of: records)
    unpricedCount = records.filter { $0.costUSD == nil }.count
    let byModel = Dictionary(grouping: records, by: \.model)
      .map { PortkeyModelSpend(model: $0.key, usd: Self.usd(of: $0.value), requestCount: $0.value.count) }
      .sorted { ($1.usd, $0.model) < ($0.usd, $1.model) }
    self.byModel = byModel
    bySource = Dictionary(grouping: records, by: \.source)
      .map { PortkeySourceSpend(source: $0.key, usd: Self.usd(of: $0.value), requestCount: $0.value.count) }
      .sorted { ($1.usd, $0.source.rawValue) < ($0.usd, $1.source.rawValue) }
    let modelRank = Dictionary(uniqueKeysWithValues: byModel.enumerated().map { ($0.element.model, $0.offset) })
    byModelAndSource = Dictionary(grouping: records) { ModelSourceKey(model: $0.model, source: $0.source) }
      .map { PortkeyModelSourceSpend(model: $0.key.model, source: $0.key.source, usd: Self.usd(of: $0.value), requestCount: $0.value.count) }
      .sorted {
        (modelRank[$0.model]!, $1.usd, $0.source.rawValue) < (modelRank[$1.model]!, $0.usd, $1.source.rawValue)
      }
  }

  public var requestCount: Int { records.count }

  // nil when the model has no request from the source.
  public func cell(model: String, source: SessionSource) -> PortkeyModelSourceSpend? {
    byModelAndSource.first { $0.model == model && $0.source == source }
  }

  // nil when every request has a cost.
  public var unpricedNote: String? {
    switch unpricedCount {
    case 0: nil
    case 1: "1 request has no price, so the total misses it."
    case let count: "\(count) requests have no price, so the total misses them."
    }
  }

  // Over the priced requests only. nil when no request has a cost.
  public var averageUSDPerRequest: Double? {
    let pricedCount = requestCount - unpricedCount
    return pricedCount > 0 ? totalUSD / Double(pricedCount) : nil
  }

  public var usdPerThousandRequests: Double? { averageUSDPerRequest.map { $0 * 1_000 } }

  // For example "DeepSeek V4.1 Flash 1017 is 99% of Portkey spend, about $0.004 per request." nil with no spend.
  public func insightSentence(locale: Locale = .current) -> String? {
    guard totalUSD > 0, let topModel = byModel.first, let averageUSDPerRequest else { return nil }
    let share = Credits.sharePercent(topModel.usd, of: totalUSD)
    return "\(ModelDisplayName.portkeyName(for: topModel.model)) is \(share)% of Portkey spend, "
      + "about \(Self.formatted(averageUSDPerRequest, locale: locale)) per request."
  }

  // Cents, for example "$0.73". An amount that rounds below 1 cent keeps a third decimal, for example "$0.004".
  // The sign is always "$", so a non-US locale shows "$10,17" and not "US$ 10,17".
  public static func formatted(_ usd: Double, locale: Locale = .current) -> String {
    "$" + formattedNumber(usd, locale: locale)
  }

  // The amount without the "$" sign, for big figures that draw the sign smaller.
  public static func formattedNumber(_ usd: Double, locale: Locale = .current) -> String {
    let fractionLength = usd == 0 || abs(usd) >= 0.0095 ? 2 : 3
    return usd.formatted(.number.precision(.fractionLength(fractionLength)).locale(locale))
  }

  private static func usd(of records: [PortkeyRecord]) -> Double {
    records.reduce(0) { $0 + ($1.costUSD ?? 0) }
  }

  private struct ModelSourceKey: Hashable {
    let model: String
    let source: SessionSource
  }
}
