import Foundation

// What the headroom and popover lines count: Copilot credits, or the US dollars of the combined budget.
public enum BudgetUnit: Sendable {
  case credits
  case usd
}

public enum RunwayInsight {
  // When the credits run out against the reset. Stale usage from a past cycle has no outlook, and an unlimited plan
  // or a cycle with no burn has no run-out.
  private enum RunOutOutlook {
    case pastReset
    case beforeReset(runOutDate: Date, daysBeforeReset: Int)
  }

  private static func runOutOutlook(usage: QuotaUsage, now: Date, days: RunwayDays) -> RunOutOutlook? {
    guard now < usage.resetDate, let estimatedRunOut = Runway.runOutDate(usage: usage, now: now, days: days) else { return nil }
    // Overage gives a run-out in the past, but the credits ran out by now at the latest.
    let runOutDate = max(estimatedRunOut, now)
    guard runOutDate < usage.resetDate else { return .pastReset }
    // The UTC days of the two dates in the sentence, so the run-out day counts. In workday mode only workdays count.
    let daysBeforeReset = days.wholeUTCDayCount(fromDayOf: runOutDate, toDayOf: usage.resetDate)
    return .beforeReset(runOutDate: runOutDate, daysBeforeReset: daysBeforeReset)
  }

  // "3 workdays". nil when no workday is left before the reset, because "0 workdays" says nothing.
  private static func gapText(daysBeforeReset: Int, days: RunwayDays) -> String? {
    daysBeforeReset > 0 ? "\(daysBeforeReset) \(days.dayWord(count: daysBeforeReset))" : nil
  }

  public static func runOutSentence(usage: QuotaUsage, now: Date, locale: Locale = .current, days: RunwayDays = .calendar) -> String? {
    runOutSentence(usage: usage, now: now, locale: locale, days: days, lastsText: "your credits last", runsOutText: "you run out")
  }

  private static func runOutSentence(
    usage: QuotaUsage, now: Date, locale: Locale, days: RunwayDays, lastsText: String, runsOutText: String
  ) -> String? {
    let resetText = day(usage.resetDate, locale: locale)
    switch runOutOutlook(usage: usage, now: now, days: days) {
    case nil: return nil
    case .pastReset?: return "At this pace \(lastsText) past the reset on \(resetText)."
    case .beforeReset(let runOutDate, let daysBeforeReset)?:
      let gapPrefix = gapText(daysBeforeReset: daysBeforeReset, days: days).map { "\($0) " } ?? ""
      return "At this pace \(runsOutText) on \(day(runOutDate, locale: locale)), \(gapPrefix)before the reset on \(resetText)."
    }
  }

  public static func limitSentence(usage: QuotaUsage, locale: Locale = .current) -> String {
    "You used all credits for this cycle. Resets \(day(usage.resetDate, locale: locale))."
  }

  // The runOutSentence and limitSentence wording for a Portkey budget from PortkeyBudget.usage.
  static func portkeyRunOutSentence(usage: QuotaUsage, now: Date, locale: Locale, days: RunwayDays) -> String? {
    runOutSentence(
      usage: usage, now: now, locale: locale, days: days,
      lastsText: "your Portkey budget lasts", runsOutText: "your Portkey budget runs out")
  }

  static func portkeyLimitSentence(usage: QuotaUsage, locale: Locale) -> String {
    "You used all of your Portkey budget for this cycle. Resets \(day(usage.resetDate, locale: locale))."
  }

  public static func portkeyOnlyBanner(
    usage: QuotaUsage?,
    spentUSD: Double,
    absence: CopilotAbsence,
    now: Date,
    locale: Locale = .current,
    days: RunwayDays = .calendar
  ) -> (headline: String, detail: String) {
    let headline: String
    if let usage {
      if usage.creditsRemaining <= 0 {
        headline = portkeyLimitSentence(usage: usage, locale: locale)
      } else {
        headline =
          portkeyRunOutSentence(usage: usage, now: now, locale: locale, days: days)
          ?? "Nothing spent on Portkey yet this month."
      }
    } else {
      headline = "\(PortkeyOnly.spentTitle(spentUSD: spentUSD, locale: locale)) spent on Portkey this month."
    }
    return (headline, PortkeyOnly.causeLine(absence, hasBudget: usage != nil))
  }

  // The highest average burn from now on that still reaches the reset with credits left.
  public static func requiredDailyBurn(usage: QuotaUsage, now: Date, days: RunwayDays = .calendar) -> Double? {
    guard !usage.isUnlimited, now < usage.resetDate else { return nil }
    let daysUntilReset = days.dayCount(from: now, to: usage.resetDate)
    guard daysUntilReset > 0 else { return nil }
    return max(usage.creditsRemaining, 0) / daysUntilReset
  }

  // "N credits/day of headroom" or "N credits/day over budget". nil when Runway.dailyHeadroom is nil.
  // With .usd the usage is in dollars and the amount reads as "$N/day".
  public static func headroomText(
    usage: QuotaUsage, now: Date, locale: Locale = .current, days: RunwayDays = .calendar, unit: BudgetUnit = .credits
  ) -> String? {
    guard let headroom = Runway.dailyHeadroom(usage: usage, now: now, days: days) else { return nil }
    let amountText =
      switch unit {
      case .credits: "\(Credits.formatted(abs(headroom), locale: locale)) credits"
      case .usd: PortkeySpend.formatted(abs(headroom), locale: locale)
      }
    let dayWord = days.dayWord()
    return headroom >= 0 ? "\(amountText)/\(dayWord) of headroom" : "\(amountText)/\(dayWord) over budget"
  }

  // Rounded down (whole credits, or cents), so the burn stays under the target. A target of 0 is not a useful
  // instruction, so it gives nil.
  static func targetBurnText(
    usage: QuotaUsage, now: Date, locale: Locale, days: RunwayDays, unit: BudgetUnit
  ) -> String? {
    guard let requiredBurn = requiredDailyBurn(usage: usage, now: now, days: days) else { return nil }
    switch unit {
    case .credits:
      let targetCredits = Int(requiredBurn.rounded(.down))
      return targetCredits > 0 ? "\(targetCredits.formatted(.number.locale(locale))) credits/\(days.dayWord())" : nil
    case .usd:
      let targetUSD = (requiredBurn * 100).rounded(.down) / 100
      return targetUSD > 0 ? "\(PortkeySpend.formatted(targetUSD, locale: locale))/\(days.dayWord())" : nil
    }
  }

  // The lines under the popover runway figure. Each line must fit about 30 characters next to the ring,
  // so the headroom text goes on a second line. nil when there is nothing useful to say.
  public static func popoverSentence(
    usage: QuotaUsage, now: Date, locale: Locale = .current, days: RunwayDays = .calendar, unit: BudgetUnit = .credits
  ) -> String? {
    let headroomLine = headroomText(usage: usage, now: now, locale: locale, days: days, unit: unit).map { "\n\($0)." } ?? ""
    switch runOutOutlook(usage: usage, now: now, days: days) {
    // The figure above already says "Lasts the cycle" with the reset day, so only the headroom line is left.
    case .pastReset?: return headroomText(usage: usage, now: now, locale: locale, days: days, unit: unit).map { "\($0)." }
    case .beforeReset(let runOutDate, let daysBeforeReset)?:
      let earlyText = gapText(daysBeforeReset: daysBeforeReset, days: days).map { "\($0) early" } ?? "before the reset"
      return "Runs out \(day(runOutDate, locale: locale)), \(earlyText).\(headroomLine)"
    case nil: break
    }
    if usage.isUnlimited { return "Unlimited plan, no run-out." }
    if usage.creditsUsed == 0 { return unit == .usd ? "Nothing spent yet." : "No credits used yet." }
    return nil
  }

  public static func resetCaption(usage: QuotaUsage, locale: Locale = .current) -> String {
    "Resets \(day(usage.resetDate, locale: locale))"
  }

  // The billing cycle resets at midnight UTC, so dates show the UTC day.
  static func day(_ date: Date, locale: Locale) -> String {
    var dayStyle = Date.FormatStyle(locale: locale, calendar: Runway.utcCalendar, timeZone: Runway.utcCalendar.timeZone)
    dayStyle = dayStyle.month(.abbreviated).day()
    return date.formatted(dayStyle)
  }
}
