import Core
import SwiftUI

// Portkey is USD against its own monthly budget. Nothing here feeds a Copilot number.
enum PortkeyText {
  // The agents that can send Portkey traffic, in the column order of the design.
  static let sources: [SessionSource] = [.pi, .opencode, .omp]

  static func costSourceNote(_ spend: PortkeySpend) -> String {
    guard spend.estimatedCount > 0 else { return "Costs come from local agent sessions. No call goes to Portkey." }
    var note = "Runway estimated \(requests(spend.estimatedCount)) using local rates. Agents recorded \(PortkeySpend.formatted(spend.recordedUSD)) in total."
    if spend.backfilledCount > 0 {
      note += " Runway filled in missing costs for \(requests(spend.backfilledCount))."
    }
    return note
  }

  static func requests(_ count: Int) -> String {
    count == 1 ? "1 request" : "\(count.formatted()) requests"
  }
}

struct PortkeySetupPromptButton: View {
  let records: [PortkeyRecord]
  @State private var promptCopied = false

  var body: some View {
    Button {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(PortkeySetupPrompt.text(records: records), forType: .string)
      promptCopied = true
    } label: {
      Label(promptCopied ? "Copied" : "Copy setup prompt", systemImage: "doc.on.doc")
    }
    .controlSize(.small)
  }
}

struct PortkeyCard: View {
  let spend: PortkeySpend
  let budgetStatus: PortkeyBudget.Status?
  var showsCostSourceNote = true
  var showsSetupPrompt = true

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.regular) {
      VStack(alignment: .leading, spacing: 12) {
        header
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          DollarFigure(usd: spend.totalUSD)
          Text("this cycle, \(PortkeyText.requests(spend.requestCount))")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        if let budgetStatus {
          Text(budgetStatus.text)
            .font(.system(size: 12.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Theme.accent(budgetStatus.health))
        }
        if spend.totalUSD > 0 {
          PortkeyModelShareBar(spend: spend)
        }
        if !spend.byModel.isEmpty {
          modelRows
          agentTiles
        }
        if let insight = spend.insightSentence() {
          Text(insight)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let unpricedNote = spend.unpricedNote {
          Text(unpricedNote)
            .captionStyle()
            .fixedSize(horizontal: false, vertical: true)
        }
        if showsSetupPrompt && !PortkeySetupPrompt.unpricedModels(in: spend.records).isEmpty {
          PortkeySetupPromptButton(records: spend.records)
          Text(PortkeySetupPrompt.disclaimer)
            .captionStyle()
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .cardStyle(padding: Theme.Spacing.section)
      if showsCostSourceNote {
        if spend.mismatchCount > 0 {
          Label("Prices differ on \(PortkeyText.requests(spend.mismatchCount)). See the Portkey tab.", systemImage: "exclamationmark.triangle")
            .captionStyle()
            .fixedSize(horizontal: false, vertical: true)
        }
        Text(PortkeyText.costSourceNote(spend))
          .captionStyle()
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      Image("PortkeyMark")
        .resizable()
        .scaledToFit()
        .frame(width: 13, height: 13)
        .foregroundStyle(Theme.portkeyModelColor(rank: 0))
        .accessibilityHidden(true)
      Text("Portkey")
        .font(.system(size: 13, weight: .semibold))
      Spacer()
      Text("USD, not credits")
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.16)))
    }
  }

  private var modelRows: some View {
    let models = spend.byModel
    let percents = Credits.sharePercents(models.map(\.usd), of: spend.totalUSD)
    return VStack(alignment: .leading, spacing: 8) {
      sectionTitle("By model")
      ForEach(Array(models.enumerated()), id: \.element.model) { rank, modelSpend in
        HStack(spacing: 8) {
          RoundedRectangle(cornerRadius: 2)
            .fill(Theme.portkeyModelColor(rank: rank))
            .frame(width: 8, height: 8)
          Text(ModelDisplayName.portkeyName(for: modelSpend.model))
            .lineLimit(1)
          Spacer()
          Text("\(percents[rank])%")
            .foregroundStyle(.secondary)
          Text(PortkeySpend.formatted(modelSpend.usd))
            .frame(minWidth: 52, alignment: .trailing)
        }
        .font(.system(size: 13))
        .monospacedDigit()
        .accessibilityElement(children: .combine)
      }
    }
  }

  private var agentTiles: some View {
    let spendBySource = Dictionary(uniqueKeysWithValues: spend.bySource.map { ($0.source, $0.usd) })
    return VStack(alignment: .leading, spacing: 8) {
      sectionTitle("By agent")
      HStack(spacing: 8) {
        ForEach(PortkeyText.sources, id: \.self) { source in
          let usd = spendBySource[source] ?? 0
          VStack(alignment: .leading, spacing: 2) {
            Text(source.displayName)
              .captionStyle()
            Text(PortkeySpend.formatted(usd))
              .font(.system(size: 13, weight: .semibold))
              .monospacedDigit()
              .foregroundStyle(usd > 0 ? .primary : .secondary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(8)
          .background(Theme.cardFill, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
          .accessibilityElement(children: .combine)
        }
      }
    }
  }

  private func sectionTitle(_ title: String) -> some View {
    Text(title)
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(.secondary)
  }
}

// One part per model, in byModel order, sized by USD.
private struct PortkeyModelShareBar: View {
  let spend: PortkeySpend

  var body: some View {
    let models = spend.byModel
    GeometryReader { proxy in
      HStack(spacing: 0) {
        ForEach(Array(models.enumerated()), id: \.element.model) { rank, modelSpend in
          Rectangle()
            .fill(Theme.portkeyModelColor(rank: rank))
            .frame(width: proxy.size.width * modelSpend.usd / spend.totalUSD)
        }
      }
    }
    .frame(height: 8)
    .background(Color.primary.opacity(0.08))
    .clipShape(RoundedRectangle(cornerRadius: 4))
    .accessibilityHidden(true)
  }
}

struct PortkeyModelTable: View {
  let spend: PortkeySpend

  var body: some View {
    let sourceTotals = Dictionary(uniqueKeysWithValues: spend.bySource.map { ($0.source, $0.usd) })
    let sources = PortkeyText.sources.filter { sourceTotals[$0] != nil }
    return VStack(alignment: .leading, spacing: Theme.Spacing.regular) {
      Text("By model")
        .font(DashboardView.cardTitleFont)
      ForEach(Array(spend.pricingWarnings.enumerated()), id: \.offset) { _, warning in
        Label(warning, systemImage: "exclamationmark.triangle")
          .font(.system(size: 12.5))
          .foregroundStyle(Theme.accent(.short))
          .fixedSize(horizontal: false, vertical: true)
      }
      Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 8) {
        GridRow {
          Text("Model")
            .gridColumnAlignment(.leading)
          ForEach(sources, id: \.self) { source in
            Text(source.displayName)
          }
          Text("Total")
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
        Divider()
        ForEach(Array(spend.byModel.enumerated()), id: \.element.model) { rank, modelSpend in
          GridRow {
            HStack(spacing: 8) {
              RoundedRectangle(cornerRadius: 2)
                .fill(Theme.portkeyModelColor(rank: rank))
                .frame(width: 8, height: 8)
              Text(ModelDisplayName.portkeyName(for: modelSpend.model))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(sources, id: \.self) { source in
              if let cell = spend.cell(model: modelSpend.model, source: source) {
                VStack(alignment: .trailing, spacing: 2) {
                  Text(PortkeySpend.formatted(cell.usd))
                  if cell.mismatchCount > 0 || cell.backfilledCount > 0 {
                    Text("Recorded \(PortkeySpend.formatted(cell.recordedUSD))")
                      .font(.system(size: 11)).foregroundStyle(.secondary)
                  }
                  Text("\(cell.requestCount) req")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                }
              } else {
                Text("N/A")
                  .foregroundStyle(.secondary)
              }
            }
            Text(PortkeySpend.formatted(modelSpend.usd))
              .fontWeight(.semibold)
          }
        }
        if spend.byModel.count > 1 {
          Divider()
          GridRow {
            Text("All models")
            ForEach(sources, id: \.self) { source in
              let usd = sourceTotals[source] ?? 0
              Text(PortkeySpend.formatted(usd))
                .foregroundStyle(usd > 0 ? .primary : .secondary)
            }
            Text(PortkeySpend.formatted(spend.totalUSD))
          }
          .fontWeight(.semibold)
        }
      }
      .font(.system(size: 12.5))
      .monospacedDigit()
      .lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .cardStyle(padding: Theme.Spacing.panel)
  }
}

// A big USD figure with a smaller "$", so the number reads first.
private struct DollarFigure: View {
  let usd: Double
  var size: CGFloat = 30

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 2) {
      Text("$")
        .font(.system(size: size * 0.55, weight: .semibold, design: .rounded))
      Text(PortkeySpend.formattedNumber(usd))
        .bigFigureStyle(size: size)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(PortkeySpend.formatted(usd))
  }
}
