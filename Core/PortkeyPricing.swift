import Foundation

// USD per million tokens. Match the provider's complete path, never a display name or a router suffix.
public struct PortkeyPricing: Sendable {
  public static let overrideURL = PriceTable.overrideURL.deletingLastPathComponent().appending(path: "portkey-prices.json")

  // Standard serverless rates checked 2026-12-18. See Core/README.md for the provider pages.
  static let bundled = PortkeyPricing(prices: [
    "accounts/fireworks/models/deepseek-v4p1-flash-1214": ModelPrice(
      standard: TokenRates(input: 0.15, cachedInput: 0.003, cacheWrite: 0, output: 0.60)
    ),
    "accounts/fireworks/models/deepseek-v4p1-flash-1017": ModelPrice(
      standard: TokenRates(input: 0.30, cachedInput: 0.006, cacheWrite: 0, output: 1.20)
    ),
    "accounts/fireworks/models/glm-5p3-flash": ModelPrice(
      standard: TokenRates(input: 0.15, cachedInput: 0.03, cacheWrite: 0, output: 0.50)
    ),
    "global.amazon.ergo-1.0": ModelPrice(
      standard: TokenRates(input: 1, cachedInput: 0.03, cacheWrite: 1.25, output: 3)
    ),
  ])

  private let prices: [String: ModelPrice]

  static func load(overrideURL: URL) throws -> Self {
    let overrides = try PriceTable.overrides(at: overrideURL)
    return Self(prices: bundled.prices.merging(overrides) { _, replacement in replacement })
  }

  private func price(for model: String) -> ModelPrice? {
    if let exact = prices[model] { return exact }
    // Portkey prefixes the upstream model id with @<integration>/.
    guard model.hasPrefix("@"), let slash = model.firstIndex(of: "/") else { return nil }
    return prices[String(model[model.index(after: slash)...])]
  }

  func apply(to record: PortkeyRecord) -> PortkeyRecord {
    let tokens = record.tokens
    guard tokens != .zero, tokens.input >= 0, tokens.cachedInput >= 0, tokens.cacheWrite >= 0, tokens.output >= 0,
      let price = price(for: record.model)
    else { return record }
    let estimate = price.usd(for: tokens)
    guard estimate.isFinite, estimate > 0 else { return record }
    var result = record
    result.estimatedCostUSD = estimate
    return result
  }
}
