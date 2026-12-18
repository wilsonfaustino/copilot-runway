@testable import Core
import Foundation
import Testing

private let flash = "@example/accounts/fireworks/models/deepseek-v4p1-flash-1214"

private func request(
  _ model: String = flash, source: SessionSource = .opencode, stored: Double? = nil,
  tokens: TokenUsage = TokenUsage(input: 1_000, cachedInput: 100_000, cacheWrite: 0, output: 250)
) -> PortkeyRecord {
  PortkeyRecord(model: model, timestamp: fixtureCycleStart, source: source, costUSD: stored, tokens: tokens)
}

@Test func comparesAgentPricesAgainstTheirOwnTokenMix() throws {
  let records = [
    request(stored: 0.0012),
    request(source: .pi, stored: 0.15, tokens: TokenUsage(input: 1_000_000, cachedInput: 0, cacheWrite: 0, output: 0)),
    request(source: .omp),
  ].map(PortkeyPricing.bundled.apply)
  let spend = PortkeySpend(records: records)
  #expect(abs(spend.totalUSD - 0.1512) < 1e-10)
  #expect(records[0].recordedCostUSD == 0.0012)
  #expect(spend.mismatchCount == 1)
  #expect(spend.backfilledCount == 1)
  let warning = try #require(spend.pricingWarnings.first)
  #expect(warning.contains("DeepSeek V4.1 Flash 1214"))
  #expect(warning.contains("in OpenCode (1 of 1)"))
  #expect(warning.contains("in Pi match"))
  #expect(spend.cell(model: flash, source: .omp)?.comparedCount == 0)
  #expect(!warning.split { !$0.isLetter }.contains("omp"))
}

@Test func noWarningForRoundingOrMissingPrice() {
  let records = [request(stored: 0.0006001), request()].map(PortkeyPricing.bundled.apply)
  #expect(PortkeySpend(records: records).pricingWarnings.isEmpty)
}

@Test func exactModelPathDoesNotMatchRoutersOtherProvidersOrMissingTokens() {
  let unknown = [
    request("@example/accounts/fireworks/routers/deepseek-v4p1-flash-1214", stored: 1),
    request("@example/accounts/fireworks/models/deepseek-v4p1-flash-1214-us"),
    request("@another/deepseek-v4p1-flash-1214"),
    request("deepseek-v4p1-flash-1214", stored: 4),
    request(stored: 2, tokens: .zero),
    request(tokens: .zero),
  ]
  #expect(unknown.map(PortkeyPricing.bundled.apply) == unknown)
}

@Test func ergoIncludesCacheWrites() throws {
  let record = request("@bedrock/global.amazon.ergo-1.0", tokens: TokenUsage(input: 1, cachedInput: 10, cacheWrite: 2, output: 4))
  let usd = try #require(PortkeyPricing.bundled.apply(to: record).costUSD)
  #expect(abs(usd - 0.0000158) < 1e-10)
}

@Test func routeOverrideWinsOverUpstreamAndSupportsLongContext() throws {
  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let rates = TokenRates(input: 1, cachedInput: 1, cacheWrite: 1, output: 1)
  let high = TokenRates(input: 2, cachedInput: 2, cacheWrite: 2, output: 2)
  let overrides = [
    flash: ModelPrice(standard: rates, longContextThreshold: 100_000, longContext: high),
    "accounts/fireworks/models/deepseek-v4p1-flash-1214": ModelPrice(standard: rates),
  ]
  try JSONEncoder().encode(overrides).write(to: url)
  let pricing = try PortkeyPricing.load(overrideURL: url)
  #expect(pricing.apply(to: request()).costUSD == 0.2025)
  #expect(pricing.apply(to: request(flash.replacingOccurrences(of: "@example", with: "@other"))).costUSD == 0.10125)
}

@Test func warningDistinguishesHistoricalDifferencesFromCurrentCosts() throws {
  let later = PortkeyRecord(
    model: flash, timestamp: fixtureCycleStart.addingTimeInterval(30), source: .opencode,
    costUSD: 0.0006, tokens: request().tokens
  )
  let records = [later, request(stored: 0.0012)].map(PortkeyPricing.bundled.apply)
  let spend = PortkeySpend(records: records)
  let warning = try #require(spend.pricingWarnings.first)
  #expect(warning.contains("OpenCode (1 of 2)"))
  #expect(warning.contains("Latest comparable costs in OpenCode match."))
}
