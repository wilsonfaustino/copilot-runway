@testable import Core
import Foundation
import Testing

private let now = utcDate("2026-10-11T00:00:00Z")
private let locale = Locale(identifier: "en_US")

@Test func overviewKeepsSavedTabKey() {
  #expect(DashboardTab(rawValue: "general")?.title == "Overview")
}

@Test func firstProviderShortfallWinsEvenWithCombinedSurplus() throws {
  let usage = makeUsage(creditsUsed: 1000, entitlement: 15000)
  let combined = try #require(CombinedBudget.make(copilot: usage, portkeySpentUSD: 25, portkeyBudgetUSD: 50))
  let budget = try #require(PortkeyBudget.usage(spentUSD: 25, budgetUSD: 50, resetDate: usage.resetDate))
  let copilot = DashboardForecast(name: "Copilot", usage: usage, unit: .credits, now: now, days: .calendar)
  let portkey = DashboardForecast(name: "Portkey", usage: budget, unit: .usd, now: now, days: .calendar, locale: locale)
  let both = DashboardForecast(name: "Combined", usage: combined.usage, unit: .usd, now: now, days: .calendar)
  #expect(both.projectedBalance == 91.5)
  #expect(both.health == .healthy)
  #expect(copilot.status == "79% left at reset")
  #expect(portkey.projectedBalance == -27.5)
  #expect(portkey.detail.contains("$1.19/day"))
  let first = try #require(DashboardForecast.firstAtRisk([copilot, portkey]))
  #expect(first.runOut == utcDate("2026-10-21T00:00:00Z"))
  let exhausted = DashboardForecast(name: "Copilot", usage: makeUsage(creditsUsed: 13000), unit: .credits, now: now, days: .calendar)
  #expect(DashboardForecast.firstAtRisk([portkey, exhausted])?.runOut == now)
  #expect(DashboardForecast.firstAtRisk([copilot]) == nil)
}

@Test func projectionsRespectCountedTimeAndMissingLimits() {
  let usage = makeUsage(creditsUsed: 70, entitlement: 400)
  let days = RunwayDays.workdays(Runway.utcCalendar.timeZone, daysOff: [LocalDay(string: "2026-10-12")!])
  // Seven elapsed weekdays, fourteen remaining after the holiday.
  let outlook = DashboardForecast(name: "Copilot", usage: usage, unit: .credits, now: now, days: days)
  #expect(outlook.projectedBalance == 190)
  for value in [makeUsage(creditsUsed: 70, isUnlimited: true), makeUsage(creditsUsed: 70, resetDate: now)] {
    let forecast = DashboardForecast(name: "Copilot", usage: value, unit: .credits, now: now, days: days)
    #expect(forecast.projectedBalance == nil)
    #expect(forecast.runOut == nil)
  }
}

@Test func creditTargetRoundsDownAndCountsWorkdays() {
  // 6000 credits left over 21 days is 285.7 a day.
  let calendarForecast = DashboardForecast(
    name: "Copilot", usage: makeUsage(creditsUsed: 6000), unit: .credits, now: now, days: .calendar, locale: locale)
  #expect(calendarForecast.detail == "Stay under 285 credits/day to reach Nov 1.")
  // 5000 credits left over 15 workdays is 333.3 a workday.
  let workdayForecast = DashboardForecast(
    name: "Copilot", usage: makeUsage(creditsUsed: 7000), unit: .credits, now: now, days: utcWorkdays, locale: locale)
  #expect(workdayForecast.detail == "Stay under 333 credits/workday to reach Nov 1.")
}

@Test func cumulativeTotalsStayLocalAndSeparateAcrossUnequalCycles() {
  let daily = [
    BurnSeries.Day(day: now, copilot: 1, portkey: 2),
    BurnSeries.Day(day: now.addingTimeInterval(86400), copilot: 0, portkey: 0),
    BurnSeries.Day(day: now.addingTimeInterval(172800), copilot: 4, portkey: 8),
  ]
  let previous = [DailyCredits(day: now, credits: 7), DailyCredits(day: now.addingTimeInterval(86400), credits: 2)]
  let series = BurnSeries(daily: daily, previous: previous, resetDate: utcDate("2026-11-01T00:00:00Z"), budget: nil, days: .calendar)
  #expect(series.cumulative.map(\.total) == [3, 3, 15])
  #expect(series.cumulative.last?.portkey == 10)
  #expect(series.previousCumulative.map(\.credits) == [7, 9])
  #expect(series.budgetPath.isEmpty)
  #expect(series.dates.count == 31)
  #expect(series.dates.last == utcDate("2026-10-31T00:00:00Z"))
}

@Test func budgetPathSkipsWeekendsAndDaysOff() {
  let days = RunwayDays.workdays(Runway.utcCalendar.timeZone, daysOff: [LocalDay(string: "2026-10-05")!])
  let series = BurnSeries(daily: [], previous: [], resetDate: utcDate("2026-11-01T00:00:00Z"), budget: 210, days: days)
  #expect(series.budgetPath.prefix(6).map { $0.rounded() } == [10, 20, 20, 20, 20, 30])
  #expect(series.budgetPath.last == 210)
}

@Test func attributionHandlesGapsInBothDirections() {
  let summary = DashboardAttribution.summary(github: 2156, local: 1740, portkeyUSD: 16.14, locale: locale)
  #expect(summary.contains("$37.70"))
  #expect(summary.contains("$33.54"))
  #expect(summary.contains("81%"))
  #expect(summary.contains("$4.16"))
  #expect(DashboardAttribution.summary(github: 0, local: 3, locale: locale).contains("exceed GitHub by 3 credits"))
  #expect(!DashboardAttribution.summary(github: 0, local: 0, locale: locale).contains("%"))
}

@Test func projectsMergeBeforeRankingAndFolding() {
  let copilot = (1...6).map { ProjectCredits(name: "project-\($0)", credits: Double($0 * 100)) }
  let portkey = [ProjectCredits(name: "project-1", credits: 10), ProjectCredits(name: "gateway", credits: 4)]
  let projects = CombinedBreakdown.projects(copilot: copilot, portkey: portkey)
  #expect(projects.first == ProjectCredits(name: "project-1", credits: 11))
  #expect(projects.count == 7)
  let rows = ProjectName.breakdown(projects)
  #expect(rows.shareTotal == 35)
  #expect(rows.items.last?.kind == .otherProjects)
  #expect(rows.items.last?.credits == 5)
}

@Test func portkeySessionsGroupByAgentAndRootAndUsePricedRequestDenominator() {
  func request(_ source: SessionSource, _ id: String?, _ usd: Double?) -> PortkeyRecord {
    PortkeyRecord(model: "flash", timestamp: now, source: source, costUSD: usd, category: .review, projectRoot: "/work/repo", sessionId: id)
  }
  let records = [
    request(.opencode, "root", 2), request(.opencode, "child", 3), request(.pi, "root", 1),
    request(.pi, "root", nil), request(.pi, nil, 4)
  ]
  let sessions = PortkeySession.top(records: records, openCodeParents: ["child": "root"])
  #expect(sessions.map(\.usd) == [5, 1])
  #expect(sessions.map(\.requests) == [2, 2])
  #expect(sessions.first?.project == "repo")
  #expect(PortkeySpend(records: records).usdPerThousandRequests == 2500)
  #expect(PortkeySpend(records: [request(.pi, "root", nil)]).usdPerThousandRequests == nil)
}

@Test func portkeyOnlyKeepsSessionsFromTheCurrentCycle() {
  let start = utcDate("2026-10-01T00:00:00Z")
  let requests = [start.addingTimeInterval(-10), start, now].map {
    PortkeyRecord(model: "flash", timestamp: $0, source: .pi, costUSD: 2, sessionId: "session")
  }
  let credits = SessionCredits.aggregate(turns: [], prices: [:], portkeyRecords: requests, cycleStart: start, now: now)
  let portkeyOnly = credits.withoutCopilot()
  #expect(portkeyOnly.portkeySessions.count == 1)
  #expect(portkeyOnly.portkeySessions.first?.usd == 4)
  #expect(portkeyOnly.portkeySessions.first?.requests == 2)
  #expect(portkeyOnly.portkeySessions.first?.date == start)
  #expect(portkeyOnly.previousPortkey.totalUSD == 2)
}
