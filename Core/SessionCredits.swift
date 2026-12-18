import Foundation

public struct SessionCredits: Sendable {
  public let copilotTokens: TokenUsage
  public let byModel: [ModelCredits]
  public let byCategory: [CategoryCredits]
  public let byModelAndCategory: [ModelCategoryCredits]
  public let bySource: [SourceCredits]
  public let byProject: [ProjectCredits]
  // Highest spend first. The dashboard shows the top SessionSpend.topCount.
  public let bySession: [SessionSpend]
  public let byDay: [DailyCredits]
  // The last cycle, one entry per UTC day from its start through the day before this cycle starts.
  public let previousByDay: [DailyCredits]
  // Same order as byModel.
  public let cacheHits: [ModelCacheHit]
  // One sentence per model with a low cache hit rate, for the dashboard note.
  public let lowCacheSentences: [String]
  // Cost per edit turn and retry rate for the dashboard By model note. nil when no model qualifies.
  public let modelEfficiencyNote: String?
  // byDay against the same days of previousByDay, for the Daily burn chart. nil without enough last cycle data.
  public let cycleComparisonSentence: String?
  // Portkey messages in the cycle, in USD. Never part of the Copilot aggregates above.
  public let portkey: PortkeySpend
  // Portkey messages before cycleStart, read with the last cycle. For the combined last cycle line.
  public let previousPortkey: PortkeySpend
  // Portkey USD per project in the cycle, for the Portkey By project card. credits holds USD.
  public let portkeyByProject: [ProjectCredits]
  public let portkeySessions: [PortkeySession]
  public let warning: String?

  public static let empty = SessionCredits(
    copilotTokens: .zero, byModel: [], byCategory: [], byModelAndCategory: [], bySource: [], byProject: [], bySession: [], byDay: [],
    previousByDay: [], cacheHits: [], lowCacheSentences: [], modelEfficiencyNote: nil, cycleComparisonSentence: nil,
    portkey: PortkeySpend(records: []), previousPortkey: PortkeySpend(records: []), portkeyByProject: [], portkeySessions: [], warning: nil
  )

  // For a user with no Copilot. The day lists keep their days with 0 credits, so the chart shows only Portkey.
  public func withoutCopilot() -> SessionCredits {
    SessionCredits(
      copilotTokens: .zero, byModel: [], byCategory: [], byModelAndCategory: [], bySource: [], byProject: [], bySession: [],
      byDay: byDay.map { DailyCredits(day: $0.day, credits: 0) },
      previousByDay: previousByDay.map { DailyCredits(day: $0.day, credits: 0) },
      cacheHits: [], lowCacheSentences: [], modelEfficiencyNote: nil, cycleComparisonSentence: nil,
      portkey: portkey, previousPortkey: previousPortkey, portkeyByProject: portkeyByProject, portkeySessions: portkeySessions, warning: warning
    )
  }

  public static func load(
    since cycleStart: Date,
    now: Date,
    piDirectory: URL = PiSessionParser.sessionsDirectory,
    openCodeDirectory: URL = OpenCodeSessionParser.dataDirectory,
    ompDirectory: URL = PiSessionParser.ompSessionsDirectory,
    copilotDirectory: URL = CopilotSessionParser.sessionStateDirectory,
    priceURL: URL = PriceTable.overrideURL,
    portkeyPriceURL: URL? = PortkeyPricing.overrideURL
  ) -> SessionCredits {
    let paths = Paths(
      pi: piDirectory, openCode: openCodeDirectory, omp: ompDirectory, copilot: copilotDirectory,
      prices: priceURL, portkeyPrices: portkeyPriceURL
    )
    return load(since: cycleStart, now: now, containers: [], paths: paths)
  }

  struct Paths {
    var pi = PiSessionParser.sessionsDirectory
    var openCode = OpenCodeSessionParser.dataDirectory
    var omp = PiSessionParser.ompSessionsDirectory
    var copilot = CopilotSessionParser.sessionStateDirectory
    var prices = PriceTable.overrideURL
    var portkeyPrices: URL? = PortkeyPricing.overrideURL
  }

  public static func load(
    since cycleStart: Date, now: Date, containers: [ContainerUsage],
    portkeyPriceURL: URL? = PortkeyPricing.overrideURL,
    environment: @escaping (String, SessionCredits) -> Void
  ) -> SessionCredits {
    load(since: cycleStart, now: now, containers: containers, paths: Paths(portkeyPrices: portkeyPriceURL), environment: environment)
  }

  static func load(
    since cycleStart: Date, now: Date, containers: [ContainerUsage], paths: Paths,
    environment: ((String, SessionCredits) -> Void)? = nil
  ) -> SessionCredits {
    var warnings: [String] = []
    let prices: [String: ModelPrice]
    do {
      prices = try PriceTable.load(overrideURL: paths.prices)
    } catch {
      prices = PriceTable.bundled
      warnings.append("prices.json is invalid. Using bundled prices.")
    }
    // One cycle back, for previousByDay. aggregate keeps the earlier records out of every current total.
    let previousCycleStart = Runway.cycleStart(resetDate: cycleStart)
    // Pi and omp share one set, so a session copied between ~/.pi and ~/.omp counts once, as Pi.
    var seen = SessionIDs()
    var portkeyRecords: [PortkeyRecord] = []
    let piTurns = PiSessionParser.turns(
      inDirectory: paths.pi, source: .pi, since: previousCycleStart, splitAt: cycleStart, seenResponseIds: &seen.pi,
      portkeyRecords: &portkeyRecords
    )
    var turns = piTurns.turns
    if piTurns.hasUndecodableFile {
      warnings.append("Cannot read some Pi sessions.")
    }
    let ompTurns = PiSessionParser.turns(
      inDirectory: paths.omp, source: .omp, since: previousCycleStart, splitAt: cycleStart, seenResponseIds: &seen.pi,
      portkeyRecords: &portkeyRecords
    )
    turns += ompTurns.turns
    if ompTurns.hasUndecodableFile {
      warnings.append("Cannot read some omp sessions.")
    }
    let copilotTurns = CopilotSessionParser.turns(inDirectory: paths.copilot, since: previousCycleStart, seenUsageIds: &seen.copilot)
    turns += copilotTurns.turns
    if copilotTurns.hasUndecodableFile {
      warnings.append("Cannot read some Copilot sessions.")
    }
    do {
      let openCodeRead = try OpenCodeSessionParser.read(inDirectory: paths.openCode, since: previousCycleStart, splitAt: cycleStart) { id in
        if !containers.isEmpty { seen.openCode.insert(id) }
      }
      turns += openCodeRead.turns
      portkeyRecords += openCodeRead.portkeyRecords
    } catch {
      seen.openCode.removeAll()
      warnings.append("Cannot read OpenCode sessions.")
    }
    // Reprice once after parsing and deduplication, before any environment, cycle or project totals.
    let pricing: PortkeyPricing?
    do {
      pricing = try paths.portkeyPrices.map { try PortkeyPricing.load(overrideURL: $0) }
    } catch {
      pricing = .bundled
      warnings.append("portkey-prices.json is invalid. Using bundled Portkey prices.")
    }
    if let pricing { portkeyRecords = portkeyRecords.map(pricing.apply) }
    // An ancestor can have no usage in the cycle, so the parent ids are read apart from the turns.
    let openCodeParents = (try? OpenCodeSessionParser.parentSessions(inDirectory: paths.openCode)) ?? [:]
    var combined = SessionData(turns: turns, portkey: portkeyRecords, parents: openCodeParents)
    if !containers.isEmpty {
      environment?("host", combined.credits(prices: prices, cycleStart: cycleStart, now: now))
    }
    for container in containers {
      var sessions = container.sessions(since: previousCycleStart, split: cycleStart, seen: &seen)
      if let pricing { sessions.portkey = sessions.portkey.map(pricing.apply) }
      environment?(container.id, sessions.credits(prices: prices, cycleStart: cycleStart, now: now))
      combined.append(sessions)
    }
    return combined.credits(
      prices: prices, cycleStart: cycleStart, now: now, warning: warnings.isEmpty ? nil : warnings.joined(separator: " ")
    )
  }

  // Every aggregate comes from the same turns, so all dashboard totals add up. turns can start in the last cycle:
  // records before cycleStart go only to previousByDay, and a turn with no record left in this cycle drops out.
  static func aggregate(
    turns: [Turn],
    prices: [String: ModelPrice],
    openCodeParents: [String: String] = [:],
    portkeyRecords: [PortkeyRecord] = [],
    cycleStart: Date,
    now: Date,
    warning: String? = nil,
    locale: Locale = .current
  ) -> SessionCredits {
    let currentTurns = turns.compactMap { turn -> Turn? in
      var currentTurn = turn
      currentTurn.records = turn.records.filter { $0.timestamp >= cycleStart }
      return currentTurn.records.isEmpty ? nil : currentTurn
    }
    let records = currentTurns.flatMap(\.records)
    let previousRecords = turns.flatMap(\.records).filter { $0.timestamp < cycleStart }
    let cacheHits = CacheHit.byModel(records: records, prices: prices)
    let projectName = ProjectName.names(of: currentTurns)
    let currentPortkeyRecords = portkeyRecords.filter { $0.timestamp >= cycleStart }
    let byDay = Credits.byDay(records: records, prices: prices, cycleStart: cycleStart, now: now, calendar: Runway.utcCalendar)
    let previousByDay = Credits.byDay(
      records: previousRecords,
      prices: prices,
      cycleStart: Runway.cycleStart(resetDate: cycleStart),
      now: cycleStart.addingTimeInterval(-1),
      calendar: Runway.utcCalendar
    )
    return SessionCredits(
      copilotTokens: records.reduce(.zero) { $0 + $1.tokens },
      byModel: Credits.byModel(records: records, prices: prices),
      byCategory: Credits.byCategory(turns: currentTurns, prices: prices),
      byModelAndCategory: Credits.byModelAndCategory(turns: currentTurns, prices: prices),
      bySource: Credits.bySource(turns: currentTurns, prices: prices),
      byProject: Credits.byProject(turns: currentTurns, prices: prices, projectName: projectName),
      bySession: Credits.bySession(turns: currentTurns, prices: prices, openCodeParents: openCodeParents, projectName: projectName),
      byDay: byDay,
      previousByDay: previousByDay,
      cacheHits: cacheHits,
      lowCacheSentences: CacheHit.lowSentences(cacheHits: cacheHits, prices: prices),
      modelEfficiencyNote: ModelEfficiency.note(ModelEfficiency.byModel(turns: currentTurns, prices: prices)),
      cycleComparisonSentence: CycleComparison.compare(current: byDay, previous: previousByDay)?.sentence(locale: locale),
      portkey: PortkeySpend(records: currentPortkeyRecords),
      previousPortkey: PortkeySpend(records: portkeyRecords.filter { $0.timestamp < cycleStart }),
      portkeyByProject: ProjectName.portkeyProjects(records: currentPortkeyRecords),
      portkeySessions: PortkeySession.top(records: currentPortkeyRecords, openCodeParents: openCodeParents),
      warning: warning
    )
  }
}
