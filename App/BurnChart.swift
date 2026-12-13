import Charts
import Core
import SwiftUI

// Keep chart interaction local so hovering never re-aggregates session records.
struct BurnChart: View {
  let series: BurnSeries
  let unit: BudgetUnit
  let average: Double
  let dayWord: String
  let portkeyOnly: Bool
  @Binding var cumulative: Bool
  @Binding var compare: Bool
  @State private var selection: Double?

  private let accent = Theme.accent(.healthy)
  private var portkeyColor: Color { portkeyOnly ? accent : accent.opacity(0.5) }
  private let guideColor = Color.primary.opacity(0.64)
  private let previousColor = Color.primary.opacity(0.43)
  private let previousStyle = StrokeStyle(lineWidth: 1.5, dash: [2, 4])
  private let guideStyle = StrokeStyle(lineWidth: 1.5, dash: [6, 4])
  private var current: [BurnSeries.Day] { cumulative ? series.cumulative : series.daily }
  private var previous: [DailyCredits] { cumulative ? series.previousCumulative : series.previous }
  private var previousTotal: Double { series.previousCumulative.last?.credits ?? 0 }
  private var showsPrevious: Bool { compare && previousTotal > 0 }
  private var count: Int { max(series.dates.count, current.count, showsPrevious ? previous.count : 0) }
  private var hasVisibleData: Bool {
    (series.cumulative.last?.total ?? 0) > 0 || showsPrevious || (cumulative && !series.budgetPath.isEmpty)
  }
  private var title: String { unit == .usd ? "Local spend" : "Local credits" }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Text(title).font(DashboardView.cardTitleFont)
        Text("UTC").foregroundStyle(.secondary)
        Spacer()
        if previousTotal > 0 {
          Toggle("Last cycle", isOn: $compare)
            .toggleStyle(.checkbox)
        }
        Picker("Display", selection: $cumulative) {
          Text("Daily").tag(false)
          Text("Cumulative").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 170)
      }
      .font(.system(size: 12))
      if hasVisibleData {
        legend
        chart
          .padding(.top, 16)
      } else {
        Text("No priced local usage to plot yet.")
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, minHeight: 80)
      }
      if showsPrevious, let comparison = series.comparison {
        Text(comparison.sentence(unit: unit))
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
      }
    }
    .cardStyle(padding: Theme.Spacing.panel)
  }

  private var averageSource: String {
    if portkeyOnly { return "Portkey" }
    return unit == .credits ? "GitHub" : "Combined"
  }

  private var legend: some View {
    HStack(spacing: 16) {
      let totals = series.cumulative.last
      if cumulative || unit == .credits {
        key(accent, "This cycle  \(amount(totals?.total ?? 0))")
      } else {
        if !portkeyOnly { key(accent, "Copilot  \(amount(totals?.copilot ?? 0))") }
        key(portkeyColor, "Portkey  \(amount(totals?.portkey ?? 0))")
      }
      if showsPrevious { key(previousColor, "Last cycle  \(amount(previousTotal))", stroke: previousStyle) }
      if cumulative {
        if let budget = series.budgetPath.last {
          key(guideColor, "Budget pace  \(amount(budget))", stroke: guideStyle)
        }
      } else {
        key(guideColor, "\(averageSource) avg  \(amount(average))/\(dayWord)", stroke: guideStyle)
      }
    }
    .font(.system(size: 12))
    .foregroundStyle(.secondary)
    .monospacedDigit()
    .lineLimit(1)
    .minimumScaleFactor(0.85)
  }

  private func key(_ color: Color, _ label: String, stroke: StrokeStyle? = nil) -> some View {
    HStack(spacing: 5) {
      if let stroke {
        Path { path in
          path.move(to: CGPoint(x: 0, y: 1))
          path.addLine(to: CGPoint(x: 18, y: 1))
        }
        .stroke(color, style: stroke)
        .frame(width: 18, height: 2)
      } else {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
      }
      Text(label)
    }
  }

  private var chart: some View {
    Chart {
      if !cumulative { dailyBars }
      if showsPrevious {
        ForEach(previous.indices, id: \.self) { index in
          let point = previous[index]
          LineMark(x: .value("Date", Double(index)), y: .value("Previous", point.credits), series: .value("Series", "Previous"))
            .foregroundStyle(previousColor)
            .lineStyle(previousStyle)
            .accessibilityHidden(true)
          accessiblePoint(index, date: point.day, value: point.credits, cycle: "Last cycle")
        }
      }
      if cumulative {
        ForEach(series.budgetPath.indices, id: \.self) { index in
          LineMark(x: .value("Date", Double(index)), y: .value("Budget pace", series.budgetPath[index]), series: .value("Series", "Budget"))
            .lineStyle(guideStyle)
            .foregroundStyle(guideColor)
            .accessibilityHidden(true)
          accessiblePoint(index, date: series.dates[index], value: series.budgetPath[index], cycle: "Budget pace")
        }
        ForEach(current.indices, id: \.self) { index in
          let point = current[index]
          LineMark(x: .value("Date", Double(index)), y: .value("Total", point.total), series: .value("Series", "Current"))
            .foregroundStyle(accent)
            .lineStyle(StrokeStyle(lineWidth: 2.5))
            .accessibilityHidden(true)
          accessiblePoint(index, date: point.day, value: point.total, cycle: "This cycle")
        }
        if let last = current.last {
          PointMark(x: .value("Date", Double(current.count - 1)), y: .value("Total", last.total))
            .foregroundStyle(accent)
            .accessibilityHidden(true)
        }
      } else {
        RuleMark(y: .value("Average", average))
          .foregroundStyle(guideColor)
          .lineStyle(guideStyle)
          .accessibilityLabel("\(averageSource) average per \(dayWord)")
          .accessibilityValue(amount(average))
      }
      if let today = series.dates.firstIndex(of: Runway.utcCalendar.startOfDay(for: .now)) {
        RuleMark(x: .value("Today", Double(today)))
          .foregroundStyle(accent.opacity(0.55))
          .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
            Text("Today").font(.caption.weight(.medium)).foregroundStyle(accent)
          }
      }
      if let selection, count > 0 {
        let index = min(max(Int(selection.rounded()), 0), count - 1)
        RuleMark(x: .value("Date", Double(index)))
          .foregroundStyle(.secondary.opacity(0.6))
          .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .plot))) {
            tooltip(index)
          }
      }
    }
    .chartXScale(domain: -0.5...(Double(count) - 0.5))
    .chartXSelection(value: $selection)
    .chartXAxis {
      AxisMarks(values: ticks) { value in
        AxisGridLine()
        AxisTick()
        if let x = value.as(Double.self) {
          AxisValueLabel(anchor: x == 0 ? .topLeading : x == Double(count - 1) ? .topTrailing : .top) {
            Text(dateLabel(Int(x)))
          }
        }
      }
    }
    .chartYAxis {
      AxisMarks { value in
        AxisGridLine()
        AxisValueLabel {
          if let y = value.as(Double.self) { Text(amount(y)) }
        }
      }
    }
    .frame(height: 193)
    .accessibilityLabel("\(cumulative ? "Cumulative" : "Daily") \(title), UTC")
  }

  @ChartContentBuilder private var dailyBars: some ChartContent {
    ForEach(current.indices, id: \.self) { index in
      let point = current[index]
      if !portkeyOnly {
        bar(index, start: 0, end: point.copilot, color: accent, provider: "Copilot")
      }
      if portkeyOnly || point.portkey > 0 {
        bar(index, start: point.copilot, end: point.total, color: portkeyColor, provider: "Portkey")
      }
    }
  }

  private func bar(_ index: Int, start: Double, end: Double, color: Color, provider: String) -> some ChartContent {
    RectangleMark(
      xStart: .value("Start", Double(index) - 0.35), xEnd: .value("End", Double(index) + 0.35),
      yStart: .value("Base", start), yEnd: .value("Amount", end)
    )
    .cornerRadius(3)
    .foregroundStyle(color)
    .accessibilityLabel("\(provider), \(dateLabel(index))")
    .accessibilityValue(amount(end - start))
  }

  // Charts groups a line into segments. Give VoiceOver one dated value per point instead.
  private func accessiblePoint(_ index: Int, date: Date, value: Double, cycle: String) -> some ChartContent {
    RectangleMark(
      xStart: .value("Start", Double(index) - 0.05), xEnd: .value("End", Double(index) + 0.05),
      yStart: .value("Base", 0.0), yEnd: .value("Amount", max(value, unit == .usd ? 0.005 : 0.5))
    )
    .opacity(0)
    .accessibilityLabel("\(cycle), \(date.formatted(DashboardView.dayLabelStyle))")
    .accessibilityValue(amount(value))
  }

  private var ticks: [Double] {
    let last = series.dates.count - 1
    return stride(from: 0, to: last - 2, by: 5).map(Double.init) + [Double(last)]
  }

  private func dateLabel(_ index: Int) -> String {
    guard series.dates.indices.contains(index) else { return "" }
    return series.dates[index].formatted(DashboardView.dayLabelStyle)
  }

  private func tooltip(_ index: Int) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      if series.dates.indices.contains(index) {
        Text(dateLabel(index)).bold()
        if current.indices.contains(index) {
          let point = current[index]
          Text("This cycle  \(amount(point.total))")
          if unit == .usd && !portkeyOnly {
            Text("Copilot \(amount(point.copilot)) · Portkey \(amount(point.portkey))")
          }
        } else {
          Text("Upcoming")
        }
        if cumulative, series.budgetPath.indices.contains(index) {
          Text("Budget pace  \(amount(series.budgetPath[index]))")
        }
      }
      if showsPrevious, previous.indices.contains(index) {
        let point = previous[index]
        Text("\(point.day.formatted(DashboardView.dayLabelStyle))  \(amount(point.credits))")
      }
    }
    .font(.caption)
    .monospacedDigit()
    .padding(8)
    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: Theme.Radius.control))
    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(Theme.cardBorder))
  }

  private func amount(_ value: Double) -> String {
    unit == .usd ? PortkeySpend.formatted(value) : Credits.formatted(value)
  }
}
