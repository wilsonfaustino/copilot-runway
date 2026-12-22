import Core
import Foundation
import Testing

// The Copilot cycle: reset 2026-11-01, so the cycle starts 2026-10-01 and now is 10 days in.
private let portkeyResetDate = utcDate("2026-11-01T00:00:00Z")
private let portkeyNow = utcDate("2026-10-11T00:00:00Z")

@Test func noBudgetGivesNoUsage() {
  #expect(PortkeyBudget.usage(spentUSD: 4, budgetUSD: nil, resetDate: portkeyResetDate) == nil)
}

// A budget of 0 would divide by 0 in the percent left, so it counts as no budget.
@Test func zeroBudgetGivesNoUsage() {
  #expect(PortkeyBudget.usage(spentUSD: 4, budgetUSD: 0, resetDate: portkeyResetDate) == nil)
}

@Test func underBudgetWithEarlyRunOutIsShort() throws {
  // 4 of 10 USD in 10 days: 0.4 USD/day, 6 USD left, 15 days, run-out 2026-10-26.
  let usage = try #require(PortkeyBudget.usage(spentUSD: 4, budgetUSD: 10, resetDate: portkeyResetDate))
  #expect(usage.creditsRemaining == 6)
  #expect(usage.entitlement == 10)
  #expect(usage.resetDate == portkeyResetDate)
  #expect(Runway.wholePercentRemaining(usage: usage) == 60)
  #expect(Runway.wholeDaysLeft(usage: usage, now: portkeyNow) == 15)
  #expect(RunwayHealth(usage: usage, now: portkeyNow) == .short)
}

@Test func underBudgetPastResetIsHealthy() throws {
  // 1 of 10 USD in 10 days: 0.1 USD/day, 9 USD left, 90 days.
  let usage = try #require(PortkeyBudget.usage(spentUSD: 1, budgetUSD: 10, resetDate: portkeyResetDate))
  #expect(usage.creditsRemaining == 9)
  #expect(Runway.wholeDaysLeft(usage: usage, now: portkeyNow) == 90)
  #expect(RunwayHealth(usage: usage, now: portkeyNow) == .healthy)
}

@Test func overBudgetGivesZeroDaysAndCritical() throws {
  let usage = try #require(PortkeyBudget.usage(spentUSD: 12, budgetUSD: 10, resetDate: portkeyResetDate))
  #expect(usage.creditsRemaining == -2)
  #expect(Runway.wholePercentRemaining(usage: usage) == 0)
  #expect(Runway.wholeDaysLeft(usage: usage, now: portkeyNow) == 0)
  #expect(RunwayHealth(usage: usage, now: portkeyNow) == .critical)
}

@Test func budgetWithNoSpendLeavesTheFullBudget() throws {
  let usage = try #require(PortkeyBudget.usage(spentUSD: 0, budgetUSD: 10, resetDate: portkeyResetDate))
  #expect(usage.creditsRemaining == 10)
  #expect(Runway.wholePercentRemaining(usage: usage) == 100)
  #expect(Runway.wholeDaysLeft(usage: usage, now: portkeyNow) == nil)
  #expect(RunwayHealth(usage: usage, now: portkeyNow) == .healthy)
}

@Test func budgetStatusIsNilWithoutABudget() {
  #expect(PortkeyBudget.status(spentUSD: 4, budgetUSD: nil, resetDate: portkeyResetDate, now: portkeyNow) == nil)
}

@Test func budgetStatusUnderBudgetGivesDollarsAndDaysLeft() {
  let status = PortkeyBudget.status(spentUSD: 4, budgetUSD: 10, resetDate: portkeyResetDate, now: portkeyNow, locale: usLocale)
  #expect(status == PortkeyBudget.Status(text: "$6.00 of $10.00 left, 15 days", health: .short))
}

@Test func budgetStatusOverBudgetStopsAtZero() {
  let status = PortkeyBudget.status(spentUSD: 12, budgetUSD: 10, resetDate: portkeyResetDate, now: portkeyNow, locale: usLocale)
  #expect(status == PortkeyBudget.Status(text: "$0.00 of $10.00 left, 0 days", health: .critical))
}

@Test func budgetStatusWithNoSpendShowsTheFullBudget() {
  let status = PortkeyBudget.status(spentUSD: 0, budgetUSD: 10, resetDate: portkeyResetDate, now: portkeyNow, locale: usLocale)
  #expect(status == PortkeyBudget.Status(text: "$10.00 of $10.00 left, no spend yet", health: .healthy))
}

@Test func budgetStatusUsesSingularDay() {
  // 5 of 5.60 USD in 10 days: 0.5 USD/day, 0.60 USD left, 1.2 days.
  let status = PortkeyBudget.status(spentUSD: 5, budgetUSD: 5.6, resetDate: portkeyResetDate, now: portkeyNow, locale: usLocale)
  #expect(status?.text == "$0.60 of $5.60 left, 1 day")
}

// Copilot-only users see no Portkey block.
@Test func blockIsHiddenWithNoRequestsAndNoBudget() {
  #expect(PortkeyBudget.showsBlock(requestCount: 0, budgetUSD: nil) == false)
  #expect(PortkeyBudget.showsBlock(requestCount: 0, budgetUSD: 0) == false)
}

@Test func emptyBudgetTextMeansNoBudget() {
  #expect(PortkeyBudget.entry(from: "", locale: usLocale) == .noBudget)
  #expect(PortkeyBudget.entry(from: "  ", locale: usLocale) == .noBudget)
  #expect(PortkeyBudget.entry(from: "0", locale: usLocale) == .noBudget)
}

@Test func budgetTextGivesTheBudget() {
  #expect(PortkeyBudget.entry(from: "25", locale: usLocale) == .budget(25))
  #expect(PortkeyBudget.entry(from: " 1,000.50 ", locale: usLocale) == .budget(1000.5))
  #expect(PortkeyBudget.entry(from: "12,5", locale: Locale(identifier: "pt_BR")) == .budget(12.5))
}

@Test func negativeOrNonNumberBudgetTextIsRefused() {
  #expect(PortkeyBudget.entry(from: "-5", locale: usLocale) == .refused)
  #expect(PortkeyBudget.entry(from: "ten", locale: usLocale) == .refused)
}

@Test func blockShowsWithRequestsOrBudget() {
  #expect(PortkeyBudget.showsBlock(requestCount: 3, budgetUSD: nil))
  #expect(PortkeyBudget.showsBlock(requestCount: 0, budgetUSD: 25))
}

// Runway.wholeDaysLeft traps on an infinite budget, so a budget too large for a Double is refused.
@Test func infiniteBudgetTextIsRefused() {
  #expect(PortkeyBudget.entry(from: "1e400", locale: usLocale) == .refused)
  #expect(PortkeyBudget.entry(from: String(repeating: "9", count: 400), locale: usLocale) == .refused)
}

@Test func budgetTextWithTrailingTextIsRefused() {
  #expect(PortkeyBudget.entry(from: "10abc", locale: usLocale) == .refused)
  #expect(PortkeyBudget.entry(from: "50/month", locale: usLocale) == .refused)
  #expect(PortkeyBudget.entry(from: "12 USD", locale: usLocale) == .refused)
  #expect(PortkeyBudget.entry(from: "10\u{BD}", locale: usLocale) == .refused)
}

@Test func budgetTextGroupingFollowsTheLocale() {
  #expect(PortkeyBudget.entry(from: "10,,500", locale: usLocale) == .refused)
  #expect(PortkeyBudget.entry(from: "1\n234", locale: Locale(identifier: "fr_FR")) == .refused)
  #expect(PortkeyBudget.entry(from: "1 234,50", locale: Locale(identifier: "fr_FR")) == .budget(1234.5))
  #expect(PortkeyBudget.entry(from: "1.234,50", locale: Locale(identifier: "pt_BR")) == .budget(1234.5))
}

// A finite budget can still give more days than Int holds, which traps in Runway.wholeDaysLeft.
@Test func budgetTextAboveTheMaximumIsRefused() {
  #expect(PortkeyBudget.entry(from: "100000000000000000000", locale: usLocale) == .refused)
  #expect(PortkeyBudget.entry(from: "1000001", locale: usLocale) == .refused)
  #expect(PortkeyBudget.entry(from: "1,000,000", locale: usLocale) == .budget(1_000_000))
}

@Test func maximumBudgetWithTinySpendGivesAStatus() {
  let status = PortkeyBudget.status(
    spentUSD: 0.000001, budgetUSD: 1_000_000, resetDate: portkeyResetDate, now: portkeyNow, locale: usLocale
  )
  #expect(status?.health == .healthy)
}

@Test func statusCountsWorkdays() {
  let status = PortkeyBudget.status(
    spentUSD: 7, budgetUSD: 12, resetDate: portkeyResetDate, now: portkeyNow, locale: usLocale, days: utcWorkdays
  )
  #expect(status?.text.hasSuffix(", 5 workdays") == true)
}

// The Portkey budget resets monthly with the Copilot cycle, so days past the reset mean nothing.
@Test func budgetStatusPastTheResetLastsTheCycle() {
  // 1 of 10 USD in 10 days: 90 days, the reset is in 21.
  let status = PortkeyBudget.status(spentUSD: 1, budgetUSD: 10, resetDate: portkeyResetDate, now: portkeyNow, locale: usLocale)
  #expect(status == PortkeyBudget.Status(text: "$9.00 of $10.00 left, lasts the cycle", health: .healthy))
}

@Test func budgetStatusRunningOutOnTheResetLastsTheCycle() {
  // 10 of 31 USD in 10 days: 1 USD/day, 21 USD left, run-out on the reset.
  let status = PortkeyBudget.status(spentUSD: 10, budgetUSD: 31, resetDate: portkeyResetDate, now: portkeyNow, locale: usLocale)
  #expect(status?.text == "$21.00 of $31.00 left, lasts the cycle")
}

@Test func workdayStatusPastTheResetLastsTheCycle() {
  let status = PortkeyBudget.status(
    spentUSD: 1, budgetUSD: 30, resetDate: portkeyResetDate, now: portkeyNow, locale: usLocale, days: utcWorkdays
  )
  #expect(status?.text == "$29.00 of $30.00 left, lasts the cycle")
}

// The pace line: the budget left per UTC date to the reset, 21 dates after portkeyNow.
@Test func dailyPaceSpreadsTheBudgetLeftOverTheDatesToTheReset() throws {
  let pace = try #require(PortkeyBudget.dailyPaceUSD(spentUSD: 4, budgetUSD: 25, resetDate: portkeyResetDate, now: portkeyNow))
  #expect(pace == 1)
}

// Today still counts as a whole date late in the day, so the pace does not jump before midnight.
@Test func dailyPaceAtMiddayCountsTodayAsAWholeDate() throws {
  let pace = try #require(
    PortkeyBudget.dailyPaceUSD(spentUSD: 4, budgetUSD: 25, resetDate: portkeyResetDate, now: utcDate("2026-10-11T13:30:00Z"))
  )
  #expect(pace == 1)
}

// One minute before the reset, today is the only date left, so the pace is the whole amount left.
@Test func dailyPaceInTheLastMinuteIsTheAmountLeft() throws {
  let pace = try #require(
    PortkeyBudget.dailyPaceUSD(spentUSD: 9, budgetUSD: 10, resetDate: portkeyResetDate, now: utcDate("2026-10-31T23:59:00Z"))
  )
  #expect(pace == 1)
}

@Test func dailyPaceWithoutBudgetIsNil() {
  #expect(PortkeyBudget.dailyPaceUSD(spentUSD: 4, budgetUSD: nil, resetDate: portkeyResetDate, now: portkeyNow) == nil)
  #expect(PortkeyBudget.dailyPaceUSD(spentUSD: 4, budgetUSD: 0, resetDate: portkeyResetDate, now: portkeyNow) == nil)
}

// Over budget there is nothing left to spend, so the line sits at 0 and not below it.
@Test func dailyPaceOverBudgetIsZero() {
  #expect(PortkeyBudget.dailyPaceUSD(spentUSD: 12, budgetUSD: 10, resetDate: portkeyResetDate, now: portkeyNow) == 0)
}

// At the reset instant no date is left, and the pace would divide by 0.
@Test func dailyPaceAtTheResetIsNil() {
  #expect(PortkeyBudget.dailyPaceUSD(spentUSD: 4, budgetUSD: 10, resetDate: portkeyResetDate, now: portkeyResetDate) == nil)
}

// The Runway card: with a budget and no spend yet, the budget lasts the cycle.
@Test func noSpendWithBudgetLastsTheCycle() throws {
  let usage = try #require(PortkeyBudget.usage(spentUSD: 0, budgetUSD: 10, resetDate: portkeyResetDate))
  #expect(PortkeyBudget.lastsTheCycle(usage: usage, requestCount: 0, now: portkeyNow))
  #expect(RunwayHealth(usage: usage, now: portkeyNow) == .healthy)
  #expect(!PortkeyBudget.lastsTheCycle(usage: usage, requestCount: 0, now: portkeyResetDate))
}

@Test func unpricedRequestsDoNotLastTheCycle() throws {
  let usage = try #require(PortkeyBudget.usage(spentUSD: 0, budgetUSD: 10, resetDate: portkeyResetDate))
  #expect(!PortkeyBudget.lastsTheCycle(usage: usage, requestCount: 3, now: portkeyNow))
}

@Test func spendFollowsTheRunwayRuleForLastsTheCycle() throws {
  let shortUsage = try #require(PortkeyBudget.usage(spentUSD: 4, budgetUSD: 10, resetDate: portkeyResetDate))
  #expect(!PortkeyBudget.lastsTheCycle(usage: shortUsage, requestCount: 5, now: portkeyNow))
  let longUsage = try #require(PortkeyBudget.usage(spentUSD: 1, budgetUSD: 30, resetDate: portkeyResetDate))
  #expect(PortkeyBudget.lastsTheCycle(usage: longUsage, requestCount: 5, now: portkeyNow))
}
