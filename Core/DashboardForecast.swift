import Foundation

// The combined balance can stay positive even if one provider runs out.
public struct DashboardForecast: Sendable {
  public let health: RunwayHealth
  public let status: String
  public let headline: String
  public let detail: String
  public let projectedBalance: Double?
  public let runOut: Date?

  public init(
    name: String, usage: QuotaUsage, unit: BudgetUnit, now: Date, days: RunwayDays, locale: Locale = .current
  ) {
    let reset = RunwayInsight.day(usage.resetDate, locale: locale)
    let remainingDays = days.dayCount(from: now, to: usage.resetDate)
    let average = Runway.averageDailyBurn(usage: usage, now: now, days: days)
    let hasLimit = !usage.isUnlimited && now < usage.resetDate
    projectedBalance = hasLimit ? usage.creditsRemaining - average * remainingDays : nil
    let end = hasLimit ? Runway.runOutDate(usage: usage, now: now, days: days) : nil
    runOut = end.flatMap { $0 < usage.resetDate ? max(now, $0) : nil }
    health = now >= usage.resetDate ? .unavailable : RunwayHealth(usage: usage, now: now, days: days)
    if now >= usage.resetDate {
      status = "Cycle ended"
      headline = "Waiting for the new cycle."
    } else if usage.isUnlimited {
      status = "Unlimited"
      headline = "\(name) has no credit limit."
    } else if usage.creditsRemaining <= 0 {
      status = "Budget used"
      headline = "\(name) has used its budget for this cycle."
    } else if let runOut {
      let date = RunwayInsight.day(runOut, locale: locale)
      status = "Runs out \(date)"
      headline = "\(name) is projected to run out on \(date)."
    } else if usage.creditsUsed == 0 {
      status = "No spend yet"
      headline = "No recorded spend for \(name) this cycle."
    } else {
      if let projectedBalance, projectedBalance >= 0, usage.entitlement > 0 {
        let percent = Credits.sharePercent(projectedBalance, of: usage.entitlement)
        status = "\(Credits.shareLabel(percent: percent, of: projectedBalance)) left at reset"
      } else {
        status = "On track"
      }
      headline = "\(name) is on track for \(reset)."
    }
    if runOut != nil, usage.creditsRemaining > 0,
      let target = RunwayInsight.targetBurnText(usage: usage, now: now, locale: locale, days: days, unit: unit)
    {
      detail = "Stay under \(target) to reach \(reset)."
    } else if let room = RunwayInsight.headroomText(usage: usage, now: now, locale: locale, days: days, unit: unit) {
      detail = room + "."
    } else {
      detail = ""
    }
  }

  public static func firstAtRisk(_ forecasts: [DashboardForecast]) -> DashboardForecast? {
    forecasts.filter { $0.runOut != nil }.min { ($0.runOut ?? .distantFuture) < ($1.runOut ?? .distantFuture) }
  }
}

public enum DashboardAttribution {
  // The provider and local estimates can differ in either direction. Never assign the gap to a task or date.
  public static func summary(
    github: Double, local: Double, portkeyUSD: Double? = nil, locale: Locale = .current
  ) -> String {
    let usd = portkeyUSD != nil
    func amount(_ credits: Double) -> String {
      usd ? PortkeySpend.formatted(credits * Credits.usdPerCredit, locale: locale) : "\(Credits.formatted(credits, locale: locale)) credits"
    }
    let total = usd ? PortkeySpend.formatted(local * Credits.usdPerCredit + (portkeyUSD ?? 0), locale: locale) : amount(local)
    let gap = github - local
    let prefix: String
    if let portkeyUSD {
      let used = PortkeySpend.formatted(github * Credits.usdPerCredit + portkeyUSD, locale: locale)
      prefix = "\(used) used · \(total) in local sessions"
    } else {
      prefix = "\(total) in local sessions"
    }
    if abs(gap) < 0.5 { return prefix + "." }
    if gap < 0 { return "\(prefix). Local Copilot estimates exceed GitHub by \(amount(-gap))." }
    let coverage = Credits.sharePercent(local, of: github)
    let matched = coverage == 100 ? "Over 99%" : Credits.shareLabel(percent: coverage, of: local)
    return "\(prefix) · \(matched) of GitHub usage matched · \(amount(gap)) unmatched."
  }
}
