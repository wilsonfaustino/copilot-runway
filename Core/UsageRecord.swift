import Foundation

public struct TokenUsage: Equatable, Sendable {
  public let input: Int
  public let cachedInput: Int
  public let cacheWrite: Int
  // Includes reasoning tokens, which bill at the output rate.
  public let output: Int

  public init(input: Int, cachedInput: Int, cacheWrite: Int, output: Int) {
    self.input = input
    self.cachedInput = cachedInput
    self.cacheWrite = cacheWrite
    self.output = output
  }

  public static let zero = TokenUsage(input: 0, cachedInput: 0, cacheWrite: 0, output: 0)

  public static func + (left: Self, right: Self) -> Self {
    Self(
      input: left.input + right.input, cachedInput: left.cachedInput + right.cachedInput,
      cacheWrite: left.cacheWrite + right.cacheWrite, output: left.output + right.output
    )
  }

  public var promptTokens: Int { input + cachedInput + cacheWrite }
}

// One assistant message billed through GitHub Copilot.
public struct UsageRecord: Equatable, Sendable {
  public let model: String
  public let timestamp: Date
  public let tokens: TokenUsage
  // The credits GitHub billed for this message, when the session file states them (Copilot CLI and app).
  // nil means Credits prices the tokens with PriceTable.
  public let billedCredits: Double?

  public init(model: String, timestamp: Date, tokens: TokenUsage, billedCredits: Double? = nil) {
    self.model = model
    self.timestamp = timestamp
    self.tokens = tokens
    self.billedCredits = billedCredits
  }
}
