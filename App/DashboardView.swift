import AppKit
import Core
import SwiftUI

struct DashboardView: View {
  static let windowId = "dashboard"
  static let cardTitleFont = Font.system(size: 13, weight: .semibold)
  // Days are UTC days (see Core/README.md), so their labels are formatted in UTC too.
  static let dayLabelStyle = Date.FormatStyle(timeZone: TimeZone(identifier: "UTC")!).month(.abbreviated).day()

  let usageStore: UsageStore
  let selection: DashboardSelection
  // The window controller owns the title bar: the tab title, the cycle dates and the Copy summary button.
  let chromeDidChange: (_ title: String, _ subtitle: String, _ canCopy: Bool) -> Void
  @AppStorage(Theme.taskPalettePreferenceKey) private var taskPalettePreference = TaskPalettePreference.unset
  @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiatesWithoutColor

  private var taskPalette: TaskPalette {
    TaskPalette.resolve(preference: taskPalettePreference, systemDifferentiatesWithoutColor: differentiatesWithoutColor)
  }

  private var chrome: [String] {
    [selection.tab.title, cycleSubtitle, usageStore.usage == nil ? "no usage" : "usage"]
  }

  var body: some View {
    tabContent(selection.tab)
      .frame(minWidth: 720, minHeight: 560)
      .onChange(of: Set(usageStore.environmentCredits.keys)) {
        if usageStore.environmentCredits[environment] == nil { environment = "all" }
      }
      .onChange(of: chrome, initial: true) {
        chromeDidChange(selection.tab.title, cycleSubtitle, usageStore.usage != nil)
      }
  }

  // Each tab scrolls on its own, so the toolbar stays in place.
  private func tabContent(_ tab: DashboardTab) -> some View {
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: Theme.Spacing.panel) {
        switch tab {
        case .general: generalTab
        case .copilot: copilotTab
        case .portkey: portkeyTab
        }
        if let sessionsWarning = usageStore.sessionsWarning {
          Text(sessionsWarning)
            .foregroundStyle(.orange)
        }
      }
      .padding(20)
      .background(OverlayScrollerStyle())
    }
    .scrollBounceBehavior(.basedOnSize)
    .id(tab)
  }

  private var copilotHealth: RunwayHealth {
    RunwayHealth(usage: usageStore.usage, hasError: usageStore.hasUsageError, now: .now, days: usageStore.runwayDays)
  }

  private var gaugeHealth: RunwayHealth {
    RunwayHealth(usage: usageStore.gaugeUsage, hasError: usageStore.hasUsageError, now: .now, days: usageStore.runwayDays)
  }

  @State private var environment = "all"

  private var breakdowns: SessionCredits {
    guard let credits = usageStore.environmentCredits[environment] else { return usageStore.sessionCredits }
    return usageStore.isPortkeyOnly ? credits.withoutCopilot() : credits
  }

  @ViewBuilder private var environmentPicker: some View {
    if !usageStore.environmentCredits.isEmpty {
      Picker("Breakdowns", selection: $environment) {
        Text("All environments").tag("all")
        Text("This Mac").tag("host")
        ForEach(usageStore.dockerEnvironments) { env in
          if usageStore.environmentCredits[env.id] != nil { Text(env.name).tag(env.id) }
        }
      }
      .fixedSize()
      let tokens = switch selection.tab {
      case .general: breakdowns.copilotTokens + breakdowns.portkey.tokens
      case .copilot: breakdowns.copilotTokens
      case .portkey: breakdowns.portkey.tokens
      }
      HStack(spacing: Theme.Spacing.panel) {
        tokenCount("Fresh input", tokens.input)
        tokenCount("Cached input", tokens.cachedInput)
        tokenCount("Cache writes", tokens.cacheWrite)
        tokenCount("Output", tokens.output)
      }
      .cardStyle(padding: Theme.Spacing.panel)
    }
  }

  private func tokenCount(_ title: String, _ count: Int) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
      Text(title).font(.callout).foregroundStyle(.secondary)
      Text(count, format: .number)
        .font(.title3.weight(.medium))
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(title) tokens")
    .accessibilityValue(count.formatted())
  }

  @State private var cumulative = false
  @State private var compare = true

  private func forecast(_ usage: QuotaUsage, name: String, unit: BudgetUnit) -> DashboardForecast {
    DashboardForecast(name: name, usage: usage, unit: unit, now: .now, days: usageStore.runwayDays)
  }

  private func portkeyUsage(resetDate: Date) -> QuotaUsage? {
    PortkeyBudget.usage(spentUSD: usageStore.portkeySpend.totalUSD, budgetUSD: usageStore.portkeyBudgetUSD, resetDate: resetDate)
  }

  @ViewBuilder
  private var generalTab: some View {
    switch usageStore.copilotState {
    case .copilot:
      if let usage = usageStore.usage {
        let combined = usageStore.combinedBudget
        let budget = combined?.usage ?? usage
        let unit: BudgetUnit = combined == nil ? .credits : .usd
        let copilot = forecast(usage, name: "Copilot", unit: .credits)
        let portkey = portkeyUsage(resetDate: usage.resetDate).map { forecast($0, name: "Portkey", unit: .usd) }
        let outlook = combined.map { forecast($0.usage, name: "Combined budget", unit: .usd) } ?? copilot
        let risk = DashboardForecast.firstAtRisk([copilot, portkey].compactMap { $0 })
        if let error = usageStore.errorMessage {
          insightBanner((error, "Showing the last successful refresh."), health: .unavailable)
        } else if let risk {
          insightBanner((risk.headline, risk.detail), health: risk.health)
        } else if combined != nil, budget.creditsUsed > 0, budget.resetDate > .now {
          insightBanner(("Both providers are on track for \(day(budget.resetDate)).", outlook.detail), health: outlook.health)
        } else {
          insightBanner((outlook.headline, outlook.detail), health: outlook.health)
        }
        HStack(alignment: .top, spacing: Theme.Spacing.regular) {
          remainingCard(budget, unit: unit, health: gaugeHealth, combined: combined)
          averageCard(spent: budget.creditsUsed, resetDate: budget.resetDate, unit: unit)
          projectionCard(outlook, unit: unit, resetDate: budget.resetDate)
          outcomesCard(usage: usage, showsUSD: true)
        }
        .fixedSize(horizontal: false, vertical: true)
        providerCard(usage: usage, copilot: copilot, portkey: portkey)
        attribution(usage, overview: true)
        burnChart(resetDate: usage.resetDate, budget: budget, unit: unit)
        environmentPicker
        overviewBreakdowns
      } else {
        errorText
      }
    case .portkeyOnly(let absence):
      if let resetDate = usageStore.cycleResetDate {
        portkeySummary(resetDate: resetDate, absence: absence)
        environmentPicker
        overviewBreakdowns
      }
    case .noPortkeyData:
      errorText
    }
  }

  private var overviewBreakdowns: some View {
    Grid(horizontalSpacing: Theme.Spacing.section, verticalSpacing: Theme.Spacing.section) {
      GridRow {
        combinedTaskCard
        projectsCard(CombinedBreakdown.projects(copilot: breakdowns.byProject, portkey: breakdowns.portkeyByProject))
      }
      GridRow {
        combinedModelCard
        combinedAgentCard
      }
    }
  }

  @ViewBuilder
  private var copilotTab: some View {
    if let usage = usageStore.usage {
      let outlook = forecast(usage, name: "Copilot", unit: .credits)
      if let error = usageStore.errorMessage {
        insightBanner((error, "Showing the last successful refresh."), health: .unavailable)
      } else {
        insightBanner((outlook.headline, outlook.detail), health: outlook.health)
      }
      HStack(alignment: .top, spacing: Theme.Spacing.regular) {
        remainingCard(usage, unit: .credits, health: copilotHealth)
        averageCard(spent: usage.creditsUsed, resetDate: usage.resetDate, unit: .credits)
        usedCard(usage)
        outcomesCard(usage: usage, showsUSD: false)
      }
      .fixedSize(horizontal: false, vertical: true)
      attribution(usage, overview: false)
      burnChart(resetDate: usage.resetDate, budget: usage, unit: .credits)
      environmentPicker
      modelCard(usage: usage)
      agentCard(usage: usage)
      HStack(alignment: .top, spacing: Theme.Spacing.section) {
        taskCard
        projectCard
      }
      .fixedSize(horizontal: false, vertical: true)
      topSessionsCard
    } else {
      errorText
    }
  }

  private var portkeyTab: some View {
    let reset = usageStore.cycleResetDate ?? PortkeyOnly.resetDate(now: .now)
    let spend = breakdowns.portkey
    return Group {
      portkeySummary(resetDate: reset)
      environmentPicker
      if !spend.byModel.isEmpty {
        PortkeyModelTable(spend: spend)
        agentStrip(breakdown: CombinedBreakdown.agents(copilot: [], portkey: spend), sources: spend.bySource.map(\.source))
        HStack(alignment: .top, spacing: Theme.Spacing.section) {
          shareCard(
            title: "By task",
            breakdown: CombinedTaskSpend.breakdown(copilot: [], portkeyRecords: spend.records),
            colors: taskColors, marksSmallShares: true
          )
          projectsCard(breakdowns.portkeyByProject)
        }
        .fixedSize(horizontal: false, vertical: true)
        portkeySessions
      } else {
        Text("No Portkey requests in this cycle.").foregroundStyle(.secondary)
      }
    }
  }

  private func attribution(_ usage: QuotaUsage, overview: Bool) -> some View {
    let total = usageStore.categoryCredits.reduce(0) { $0 + $1.credits }
    let portkey = overview && usageStore.combinedBudget != nil ? usageStore.portkeySpend.totalUSD : nil
    return VStack(alignment: .leading, spacing: 4) {
      if overview, usageStore.combinedBudget == nil, usageStore.portkeySpend.requestCount > 0 {
        Text("Budget metrics and the chart cover Copilot only. Local breakdowns include Portkey.")
      }
      Text(DashboardAttribution.summary(github: usage.creditsUsed, local: total, portkeyUSD: portkey))
      if overview, let note = usageStore.portkeySpend.unpricedNote {
        Text("Portkey · " + note)
      }
    }
    .font(.system(size: 12.5))
    .foregroundStyle(.secondary)
    .textSelection(.enabled)
  }

  private var errorText: some View {
    Text(usageStore.errorMessage ?? "Loading usage from GitHub.")
      .foregroundStyle(.secondary)
  }

  private var cycleSubtitle: String {
    if usageStore.isPortkeyOnly, let resetDate = usageStore.cycleResetDate {
      return "Portkey only · \(cycleRange(resetDate: resetDate))"
    }
    guard let usage = usageStore.usage else { return "" }
    return "Cycle \(cycleRange(resetDate: usage.resetDate))"
  }

  private func cycleRange(resetDate: Date) -> String {
    let cycleStart = Runway.cycleStart(resetDate: resetDate)
    let lastCycleDay = Runway.lastCycleDay(resetDate: resetDate)
    return "\(day(cycleStart)) to \(day(lastCycleDay)) · resets \(day(resetDate))"
  }

  // MARK: Insight banner

  private func insightBanner(_ text: (headline: String, detail: String), health: RunwayHealth) -> some View {
    let accent = Theme.accent(health)
    let (headline, detail) = text
    return HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.regular) {
      Image(systemName: bannerSymbolName(health: health))
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(accent)
      Text("\(Text(headline).bold()) \(Text(detail).foregroundStyle(.secondary))")
        .font(.system(size: 13.5))
        .lineSpacing(2)
        .textSelection(.enabled)
    }
    .padding(.vertical, 12)
    .padding(.horizontal, Theme.Spacing.panel)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(accent.opacity(0.28)))
  }

  private func bannerSymbolName(health: RunwayHealth) -> String {
    if selection.tab != .portkey, usageStore.hasUsageError, let usageError = usageStore.usageError {
      return RunwayGlyph.menuBarSymbolName(error: usageError)
    }
    switch health {
    case .healthy: return "checkmark.circle"
    case .short: return "exclamationmark.triangle"
    case .critical: return "exclamationmark.octagon"
    case .unavailable: return "questionmark.circle"
    }
  }

  // MARK: KPI cards

  private func kpiCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
      Text(title)
        .font(.system(size: 12.5))
        .foregroundStyle(.secondary)
      content()
    }
    .lineLimit(1)
    .minimumScaleFactor(0.6)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .cardStyle(padding: Theme.Spacing.panel)
  }

  private func kpiDetail(_ text: String) -> some View {
    Text(text)
      .font(.system(size: 12.5))
      .monospacedDigit()
  }

  private func amount(_ value: Double, unit: BudgetUnit) -> String {
    unit == .usd ? PortkeySpend.formatted(value) : Credits.formatted(value)
  }

  private func remainingCard(_ usage: QuotaUsage, unit: BudgetUnit, health: RunwayHealth, combined: CombinedBudget? = nil) -> some View {
    kpiCard("Remaining") {
      if usage.isUnlimited {
        Text("Unlimited").bigFigureStyle()
      } else {
        Text(amount(max(0, usage.creditsRemaining), unit: unit)).bigFigureStyle()
        if let combined {
          combinedBar(parts: combined.parts(mode: .left), color: Theme.accent(health))
        } else {
          shareBar(fraction: MenuBarTitle.gaugeFraction(usage: usage, mode: .left), color: Theme.accent(health))
        }
        let percent = Runway.wholeGaugePercent(usage: usage, mode: .left)
        kpiDetail("\(percent)% of \(amount(usage.entitlement, unit: unit))\(unit == .credits ? " credits" : "")")
      }
    }
  }

  private func averageCard(spent: Double, resetDate: Date, unit: BudgetUnit) -> some View {
    let days = usageStore.runwayDays
    let average = Runway.averageDailyBurn(credits: spent, resetDate: resetDate, now: .now, days: days)
    return kpiCard("Average daily burn") {
      Text(amount(average, unit: unit)).bigFigureStyle()
      kpiDetail("\(unit == .usd ? "USD" : "credits") per \(days.dayWord())")
    }
  }

  private func usedCard(_ usage: QuotaUsage) -> some View {
    kpiCard("Credits used") {
      Text(Credits.formatted(usage.creditsUsed)).bigFigureStyle()
      kpiDetail("Reported by GitHub")
    }
  }

  private func projectionCard(_ outlook: DashboardForecast, unit: BudgetUnit, resetDate: Date) -> some View {
    kpiCard("Projected at reset") {
      if let balance = outlook.projectedBalance, !usageStore.hasUsageError {
        Text(amount(abs(balance), unit: unit)).bigFigureStyle()
          .foregroundStyle(balance < 0 ? Theme.accent(outlook.health) : Color.primary)
        kpiDetail("\(balance < 0 ? "Shortfall" : "Left") on \(day(resetDate))\(unit == .credits ? " · credits" : "")")
      } else {
        Text("N/A").bigFigureStyle()
        kpiDetail(usageStore.hasUsageError ? "Awaiting refresh" : outlook.status)
      }
    }
  }

  // Overview shows cost per PR in USD, the Copilot tab shows credits per PR authored.
  private func outcomesCard(usage: QuotaUsage, showsUSD: Bool) -> some View {
    let title = showsUSD ? "Cost per authored PR" : "Credits per authored PR"
    return kpiCard(title) {
      if usageStore.organization == nil {
        Text("--").bigFigureStyle()
        Text("Set a GitHub organization in Settings to see \(showsUSD ? "cost per PR" : "credits per PR authored").")
          .font(.system(size: 12))
          .lineLimit(3)
          .fixedSize(horizontal: false, vertical: true)
        Button("Open Settings") {
          usageStore.settingsTab = .sources
          SettingsWindowController.show(usageStore: usageStore)
        }
        .buttonStyle(.link)
        .controlSize(.small)
      } else {
        if let outcomes = usageStore.outcomes {
          if showsUSD {
            let combined = usageStore.combinedBudget
            Text(
              outcomes.usdPerPRAuthored(copilotCreditsUsed: usage.creditsUsed, combined: combined).map { PortkeySpend.formatted($0) }
                ?? "No PRs yet"
            )
            .bigFigureStyle()
            kpiDetail("\(GitHubOutcomes.countText(outcomes.prsMerged)) merged · \(GitHubOutcomes.countText(outcomes.prsOpen)) open")
              .lineLimit(1)
              .minimumScaleFactor(0.85)
              .help(
                "Spend this cycle (\(combined == nil ? "Copilot only" : "Copilot plus Portkey")) divided by the merged and open PRs you created this cycle. Closed PRs that were not merged are not counted."
              )
          } else {
            Text(outcomes.creditsPerPRAuthored(creditsUsed: usage.creditsUsed).map { Credits.formatted($0) } ?? "No PRs yet")
              .bigFigureStyle()
            kpiDetail("\(GitHubOutcomes.countText(outcomes.prsMerged)) merged · \(GitHubOutcomes.countText(outcomes.prsOpen)) open")
            kpiDetail("\(GitHubOutcomes.countText(outcomes.prsReviewed)) reviewed · \(GitHubOutcomes.countText(outcomes.commits)) commits")
              .lineLimit(2)
              .minimumScaleFactor(0.75)
              .help("Only merged and open PRs you created this cycle count toward credits per PR.")
          }
        } else {
          Text("--").bigFigureStyle()
          if usageStore.outcomesError == nil {
            kpiDetail("Loading outcomes from GitHub.")
          }
        }
        if let outcomesError = usageStore.outcomesError {
          Text(outcomesError)
            .font(.system(size: 12))
            .foregroundStyle(.orange)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  private func portkeySummary(resetDate: Date, absence: CopilotAbsence? = nil) -> some View {
    let spend = usageStore.portkeySpend
    let budget = portkeyUsage(resetDate: resetDate)
    let outlook = budget.map { forecast($0, name: "Portkey", unit: .usd) }
    return Group {
      if let absence {
        insightBanner(
          RunwayInsight.portkeyOnlyBanner(
            usage: budget, spentUSD: spend.totalUSD, absence: absence, now: .now, days: usageStore.runwayDays
          ), health: outlook?.health ?? .unavailable
        )
      } else if let outlook {
        insightBanner((outlook.headline, outlook.detail), health: outlook.health)
      } else {
        insightBanner(("Portkey has no monthly budget.", "Set a budget to see your runway."), health: .unavailable)
      }
      HStack(alignment: .top, spacing: Theme.Spacing.regular) {
        if let budget, let outlook {
          remainingCard(budget, unit: .usd, health: outlook.health)
        } else {
          kpiCard("Remaining") {
            Text("No budget").bigFigureStyle(size: 24)
            Button("Set monthly budget") {
              usageStore.settingsTab = .sources
              SettingsWindowController.show(usageStore: usageStore)
            }.buttonStyle(.link)
          }
        }
        averageCard(spent: spend.totalUSD, resetDate: resetDate, unit: .usd)
        if absence != nil, let outlook {
          projectionCard(outlook, unit: .usd, resetDate: resetDate)
        } else {
          kpiCard("Spend this cycle") {
            Text(PortkeySpend.formatted(spend.totalUSD)).bigFigureStyle()
            kpiDetail(PortkeyText.requests(spend.requestCount))
          }
        }
        kpiCard("Cost per \(1_000.formatted()) requests") {
          Text(spend.usdPerThousandRequests.map { PortkeySpend.formatted($0) } ?? "N/A").bigFigureStyle()
          kpiDetail("\((spend.requestCount - spend.unpricedCount).formatted()) of \(spend.requestCount.formatted()) priced")
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: 4) {
        if absence != nil, budget != nil {
          Text("\(PortkeySpend.formatted(spend.totalUSD)) spent across \(PortkeyText.requests(spend.requestCount)).")
        }
        Text(PortkeyText.costSourceNote(spend))
        if let note = spend.unpricedNote { Text(note).foregroundStyle(Theme.accent(.short)) }
      }
      .font(.system(size: 12.5))
      .foregroundStyle(.secondary)
      burnChart(resetDate: resetDate, budget: budget, unit: .usd, portkeyOnly: true)
    }
  }

  // MARK: By provider

  private func providerCard(usage: QuotaUsage, copilot: DashboardForecast, portkey: DashboardForecast?) -> some View {
    let rows = ProviderRows.rows(
      copilotUsage: usage, portkeySpend: usageStore.portkeySpend, portkeyBudgetUSD: usageStore.portkeyBudgetUSD,
      mode: usageStore.gaugeMode, days: usageStore.runwayDays, now: .now)
    return VStack(alignment: .leading, spacing: Theme.Spacing.regular) {
      Text("By provider")
        .font(Self.cardTitleFont)
      ForEach(rows, id: \.tab) { row in
        let outlook = row.tab == .portkey ? portkey : copilot
        let stale = row.tab == .copilot && usageStore.hasUsageError
        let status = stale ? "Last refresh" : outlook?.status ?? "No budget"
        let color = Theme.accent(stale ? .unavailable : outlook?.health ?? .healthy)
        Button {
          selection.tab = row.tab
          selection.chosenTab = row.tab
          DashboardDefaults.save(row.tab.rawValue, forKey: DashboardDefaults.tabKey)
        } label: {
          providerRowView(row, status: status, color: color)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.accessibilityLabel + ", " + status)
        .accessibilityHint("Opens the \(row.tab.title) tab")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .cardStyle(padding: Theme.Spacing.panel)
  }

  private func providerRowView(_ row: ProviderRow, status: String, color: Color) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
      HStack(alignment: .firstTextBaseline) {
        Text(row.tab.title)
          .font(.system(size: 12, weight: .medium))
        Spacer()
        kpiDetail(status).foregroundStyle(color).padding(.trailing, 8)
        kpiDetail(row.amountText).frame(minWidth: 160, alignment: .trailing)
        kpiDetail(row.burnText).frame(minWidth: 100, alignment: .trailing)
          .foregroundStyle(.secondary)
        Image(systemName: "chevron.right")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
      }
      if let barFraction = row.barFraction {
        shareBar(fraction: barFraction, color: color)
      }
    }
    .contentShape(Rectangle())
  }

  // MARK: Share cards

  private var taskColors: [ShareItem.ID: Color] {
    Dictionary(uniqueKeysWithValues: TaskCategory.allCases.map { (.entry($0.displayName), Theme.taskColor($0, palette: taskPalette)) })
  }

  private var taskCard: some View {
    shareCard(
      title: "By task",
      breakdown: ShareBreakdown.tasks(breakdowns.byCategory),
      colors: taskColors,
      marksSmallShares: true
    )
  }

  // Overview: Copilot and Portkey in USD. In Portkey only mode categoryCredits is empty, so the card shows Portkey alone.
  private var combinedTaskCard: some View {
    shareCard(
      title: "By task",
      breakdown: CombinedTaskSpend.breakdown(copilot: breakdowns.byCategory, portkeyRecords: breakdowns.portkey.records),
      colors: taskColors,
      marksSmallShares: true
    )
  }

  // The notes also show with no priced spend, because they explain the empty text.
  private var combinedModelCard: some View {
    let breakdown = CombinedBreakdown.models(copilot: breakdowns.byModel, portkey: breakdowns.portkey)
    var footnotes: [String] = []
    if breakdowns.byModel.contains(where: \.isMissingPrice) {
      footnotes.append("Copilot: some messages have no price, so the total misses them.")
    }
    return shareCard(
      title: "By model", breakdown: breakdown, colors: Theme.modelColors(for: breakdown), footnotes: footnotes, showsFullNameOnHover: true
    )
  }

  // Portkey-only mode empties sourceCredits, so the colors also come from the Portkey sources.
  private var combinedAgentCard: some View {
    let sources = Set(breakdowns.bySource.map(\.source) + breakdowns.portkey.bySource.map(\.source))
    return shareCard(
      title: "By agent",
      breakdown: CombinedBreakdown.agents(copilot: breakdowns.bySource, portkey: breakdowns.portkey),
      colors: Dictionary(uniqueKeysWithValues: sources.map { (.entry($0.displayName), Theme.agentColor($0)) })
    )
  }

  private func modelCard(usage: QuotaUsage) -> some View {
    let breakdown = ShareBreakdown.models(
      breakdowns.byModel, githubCredits: environment == "all" ? usage.creditsUsed : 0, namedModelLimit: ShareBreakdown.taskSplitModelLimit
    )
    var footnotes: [String] = []
    if let unpricedModelsNote = ShareBreakdown.unpricedModelsNote(breakdowns.byModel) {
      footnotes.append(unpricedModelsNote)
    }
    if !breakdowns.lowCacheSentences.isEmpty {
      footnotes.append(breakdowns.lowCacheSentences.joined(separator: " "))
    }
    if let modelEfficiencyNote = breakdowns.modelEfficiencyNote {
      footnotes.append(modelEfficiencyNote)
    }
    return shareCard(
      title: "By model",
      breakdown: breakdown,
      colors: [:],
      taskSplit: ModelTaskSplit(breakdown: breakdown, modelCategoryCredits: breakdowns.byModelAndCategory),
      footnotes: footnotes,
      notInLocalSessionsNote: usageStore.copilotReviewCount.flatMap { reviewCount in
        breakdown.copilotReviewNote(reviewCount: reviewCount, modelCredits: breakdowns.byModel)
      }
    )
  }

  private func agentCard(usage: QuotaUsage) -> some View {
    let sourceCredits = breakdowns.bySource
    let breakdown = ShareBreakdown.local(entries: sourceCredits.map { ($0.source.displayName, $0.credits) })
    let rates = sourceCredits.map { source in
      let average = Runway.averageDailyBurn(credits: source.credits, resetDate: usage.resetDate, now: .now, days: usageStore.runwayDays)
      return "\(source.source.displayName) \(Credits.formatted(average))"
    }
    let note = "Credits per \(usageStore.runwayDays.dayWord())  ·  " + rates.joined(separator: "  ·  ")
    return agentStrip(breakdown: breakdown, sources: sourceCredits.map(\.source), note: note)
  }

  private var projectCard: some View {
    let breakdown = ProjectName.breakdown(breakdowns.byProject)
    let projectCount = breakdowns.byProject.count
    return shareCard(
      title: "By project",
      breakdown: breakdown,
      colors: Theme.projectColors(for: breakdown),
      insight: ProjectName.insight(breakdown),
      footnotes: breakdown.isEmpty
        ? []
        : ["\(projectCount == 1 ? "1 project" : "\(projectCount) projects") · Worktrees count with their repo."],
      showsFullNameOnHover: true
    )
  }

  private func projectsCard(_ projects: [ProjectCredits]) -> some View {
    let rows = ProjectName.breakdown(projects)
    let breakdown = ShareBreakdown(shareTotal: rows.shareTotal, items: rows.items, unit: ShareBreakdown.localUSDUnit, isUSD: true)
    return shareCard(
      title: "By project", breakdown: breakdown, colors: Theme.projectColors(for: breakdown),
      footnotes: projects.isEmpty ? [] : ["\(projects.count) \(projects.count == 1 ? "project" : "projects") · Worktrees count with their repo."],
      showsFullNameOnHover: true
    )
  }

  private func agentStrip(breakdown: ShareBreakdown, sources: [SessionSource], note: String? = nil) -> some View {
    let colors = Dictionary(uniqueKeysWithValues: sources.map { (ShareItem.ID.entry($0.displayName), Theme.agentColor($0)) })
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("By agent").font(Self.cardTitleFont)
        Spacer()
        Text("\(breakdown.formattedAmount(breakdown.shareTotal)) \(breakdown.unit)").foregroundStyle(.secondary)
      }
      if breakdown.isEmpty {
        Text("No priced sessions in this cycle.").foregroundStyle(.secondary)
      } else {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 20), count: min(3, breakdown.items.count))
        LazyVGrid(columns: columns, spacing: 12) {
          ForEach(breakdown.items) { item in
            VStack(spacing: 6) {
              HStack {
                Text(item.name)
                Spacer()
                Text(breakdown.formattedAmount(item.credits))
                Text(Credits.shareLabel(percent: item.share, of: item.credits)).foregroundStyle(.secondary)
              }
              shareBar(fraction: item.credits / breakdown.shareTotal, color: colors[item.id] ?? .secondary)
            }
            .accessibilityElement(children: .combine)
          }
        }
      }
      if let note, !breakdown.isEmpty { Text(note).foregroundStyle(.secondary) }
    }
    .font(.system(size: 12.5))
    .monospacedDigit()
    .cardStyle(padding: Theme.Spacing.panel)
  }

  private var portkeySessions: some View {
    let sessions = breakdowns.portkeySessions
    let total = breakdowns.portkey.totalUSD
    let colors = Theme.projectColors(for: ProjectName.breakdown(breakdowns.portkeyByProject))
    return VStack(alignment: .leading, spacing: Theme.Spacing.section) {
      HStack {
        Text("Top sessions").font(Self.cardTitleFont)
        Spacer()
        if !sessions.isEmpty {
          let share = Credits.sharePercent(sessions.reduce(0) { $0 + $1.usd }, of: total)
          Text("\(share)%").bigFigureStyle(size: 24)
          Text("of spend in \(sessions.count) \(sessions.count == 1 ? "session" : "sessions")").foregroundStyle(.secondary)
        }
      }
      if let top = sessions.first {
        ForEach(Array(sessions.enumerated()), id: \.offset) { index, session in
          sessionRow(
            rank: index + 1,
            label: "\(day(session.date)) · \(session.source.displayName) · \(session.model) · \(session.task.displayName)",
            detail: "\(session.project) · \(PortkeyText.requests(session.requests))",
            amount: PortkeySpend.formatted(session.usd), share: (session.usd / total).formatted(.percent.precision(.fractionLength(1))),
            fraction: session.usd / top.usd, color: colors[.entry(session.project)] ?? Theme.otherModelsColor
          )
        }
      } else {
        Text("No priced requests with session IDs this cycle.").foregroundStyle(.secondary)
      }
    }
    .font(.system(size: 12.5))
    .cardStyle(padding: Theme.Spacing.panel)
  }

  // MARK: Top sessions

  private var topSessionsCard: some View {
    let sessions = breakdowns.bySession
    let localTotal = sessions.reduce(0) { $0 + $1.credits }
    let topSessions = Array(sessions.prefix(SessionSpend.topCount))
    // A session bar takes its project's color, gray when the project folds into "Other projects".
    let projectColors = Theme.projectColors(for: ProjectName.breakdown(breakdowns.byProject))
    return VStack(alignment: .leading, spacing: Theme.Spacing.regular) {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
        Text("Top sessions")
          .font(Self.cardTitleFont)
        Spacer()
        if !topSessions.isEmpty {
          Text("\(SessionSpend.topShare(sessions, of: localTotal))%")
            .bigFigureStyle(size: 26)
          Text("of credits in \(topSessions.count == 1 ? "1 session" : "\(topSessions.count) sessions")")
            .font(.system(size: 12)).foregroundStyle(.secondary)
        }
      }
      .lineLimit(1)
      .minimumScaleFactor(0.6)
      if let topSentence = SessionSpend.topSentence(sessions) {
        Text(topSentence)
          .font(.system(size: 12.5))
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
        VStack(alignment: .leading, spacing: Theme.Spacing.section) {
          ForEach(Array(topSessions.enumerated()), id: \.offset) { index, session in
            sessionRow(
              rank: index + 1, label: session.label(),
              detail: "\(session.project) · \(session.turnCount) \(session.turnCount == 1 ? "turn" : "turns")",
              amount: Credits.formatted(session.credits) + " credits", share: session.sharePercentText(of: localTotal),
              fraction: topSessions[0].credits > 0 ? session.credits / topSessions[0].credits : 0,
              color: projectColors[.entry(session.project)] ?? Theme.otherModelsColor
            )
          }
        }
        Text("Labels use date, agent, top model and biggest task. No prompt text or titles. This cycle only.")
          .font(.system(size: 12)).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text("No local sessions in this cycle.")
          .font(.system(size: 12)).foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .cardStyle(padding: Theme.Spacing.panel)
  }

  // The bar is scaled to the top session, so the first row is always full width.
  private func sessionRow(
    rank: Int, label: String, detail: String, amount: String, share: String, fraction: Double, color: Color
  ) -> some View {
    return VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.regular) {
        Text("\(rank)")
          .foregroundStyle(.secondary)
          .frame(width: 14, alignment: .trailing)
        VStack(alignment: .leading, spacing: 2) {
          Text(label)
          Text(detail)
            .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        Spacer()
        Text(amount)
        Text(share)
          .foregroundStyle(.secondary)
          .frame(minWidth: 48, alignment: .trailing)
      }
      .font(.system(size: 12.5))
      .monospacedDigit()
      .lineLimit(1)
      shareBar(fraction: fraction, color: color)
        .padding(.leading, 14 + Theme.Spacing.regular)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(rank). \(label), \(detail)")
    .accessibilityValue("\(amount), \(share) of local usage")
  }

  // Items without a color in colors are the folded "Other models" item. A task split draws one bar per model instead.
  private func shareCard(
    title: String,
    breakdown: ShareBreakdown,
    colors: [ShareItem.ID: Color],
    insight: String? = nil,
    taskSplit: ModelTaskSplit? = nil,
    footnotes: [String] = [],
    marksSmallShares: Bool = false,
    notInLocalSessionsNote: String? = nil,
    showsFullNameOnHover: Bool = false
  ) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.regular) {
      HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
        Text(title)
          .font(Self.cardTitleFont)
        Spacer()
        Text(breakdown.formattedAmount(breakdown.shareTotal))
          .bigFigureStyle(size: 26)
        Text(breakdown.unit)
          .font(.system(size: 12)).foregroundStyle(.secondary)
      }
      .lineLimit(1)
      .minimumScaleFactor(0.6)
      if let insight {
        Text(insight)
          .font(.system(size: 12.5))
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
      }
      if !breakdown.isEmpty, let taskSplit {
        ModelTaskSplitView(
          breakdown: breakdown, taskSplit: taskSplit, taskPalette: taskPalette, notInLocalSessionsNote: notInLocalSessionsNote
        )
      } else if !breakdown.isEmpty {
        ShareBreakdownView(
          breakdown: breakdown, colors: colors, marksSmallShares: marksSmallShares, notInLocalSessionsNote: notInLocalSessionsNote,
          highlightsOnHover: true, showsFullNameOnHover: showsFullNameOnHover
        )
      } else {
        Text(breakdown.isUSD ? "No priced spend in this cycle." : "No local sessions in this cycle.")
          .font(.system(size: 12)).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
      ForEach(footnotes, id: \.self) { footnote in
        Text(footnote)
          .font(.system(size: 12)).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .cardStyle(padding: Theme.Spacing.panel)
  }

  private func shareBar(fraction: Double, color: Color) -> some View {
    RoundedRectangle(cornerRadius: Theme.Radius.bar)
      .fill(.quaternary)
      .frame(height: 6)
      .overlay(alignment: .leading) {
        GeometryReader { proxy in
          RoundedRectangle(cornerRadius: Theme.Radius.bar)
            .fill(color)
            .frame(width: proxy.size.width * min(max(fraction, 0), 1))
        }
      }
  }

  private func combinedBar(parts: GaugeParts, color: Color) -> some View {
    RoundedRectangle(cornerRadius: Theme.Radius.bar)
      .fill(color.opacity(RunwayGlyph.trackOpacity))
      .frame(height: 6)
      .overlay(alignment: .leading) {
        GeometryReader { proxy in
          if parts.portkey > 0 {
            RoundedRectangle(cornerRadius: Theme.Radius.bar)
              .fill(color.opacity(RunwayGlyph.portkeyOpacity))
              .frame(width: proxy.size.width * min(max(parts.total, 0), 1))
          }
          RoundedRectangle(cornerRadius: Theme.Radius.bar)
            .fill(color)
            .frame(width: proxy.size.width * min(max(parts.copilot, 0), 1))
        }
      }
  }

  private func burnChart(resetDate: Date, budget: QuotaUsage?, unit: BudgetUnit, portkeyOnly: Bool = false) -> some View {
    let current: [BurnSeries.Day]
    let previous: [DailyCredits]
    if unit == .usd {
      current = CombinedDailyBurn.days(copilot: usageStore.dailyCredits, portkeyRecords: usageStore.portkeySpend.records)
        .map { BurnSeries.Day(day: $0.day, copilot: portkeyOnly ? 0 : $0.copilotUSD, portkey: $0.portkeyUSD) }
      previous = CombinedDailyBurn.days(copilot: usageStore.previousDailyCredits, portkeyRecords: usageStore.previousPortkeySpend.records)
        .map { DailyCredits(day: $0.day, credits: portkeyOnly ? $0.portkeyUSD : $0.totalUSD) }
    } else {
      current = usageStore.dailyCredits.map { BurnSeries.Day(day: $0.day, copilot: $0.credits, portkey: 0) }
      previous = usageStore.previousDailyCredits
    }
    let days = usageStore.runwayDays
    let series = BurnSeries(
      daily: current, previous: previous, resetDate: resetDate,
      budget: budget?.isUnlimited == true ? nil : budget?.entitlement, days: days
    )
    let spent = budget?.creditsUsed ?? usageStore.portkeySpend.totalUSD
    return BurnChart(
      series: series, unit: unit,
      average: Runway.averageDailyBurn(credits: spent, resetDate: resetDate, now: .now, days: days),
      dayWord: days.dayWord(), portkeyOnly: portkeyOnly, cumulative: $cumulative, compare: $compare
    )
  }

  private func day(_ date: Date) -> String {
    date.formatted(Self.dayLabelStyle)
  }
}
