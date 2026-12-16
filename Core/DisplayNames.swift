import Foundation

extension SessionSource {
  public var displayName: String {
    switch self {
    case .pi: "Pi"
    case .opencode: "OpenCode"
    case .omp: "omp"
    case .copilotCli: "Copilot CLI"
    case .copilotApp: "Copilot app"
    }
  }
}

extension TaskCategory {
  public var displayName: String { rawValue.capitalized }
}

// Names are as GitHub writes them on https://docs.github.com/en/copilot/reference/copilot-billing/models-and-pricing.
// Keys are the ids in PriceTable.bundled.
public enum ModelDisplayName {
  public static let bundled: [String: String] = [
    "gpt-5-mini": "GPT-5 mini",
    "gpt-5.3-codex": "GPT-5.3-Codex",
    "gpt-5.4": "GPT-5.4",
    "gpt-5.4-mini": "GPT-5.4 mini",
    "gpt-5.4-nano": "GPT-5.4 nano",
    "gpt-5.5": "GPT-5.5",
    "gpt-5.6-luna": "GPT-5.6 Luna",
    "gpt-5.6-sol": "GPT-5.6 Sol",
    "gpt-5.6-terra": "GPT-5.6 Terra",
    "gpt-6-astra": "GPT-6 Astra",
    "gpt-6-luna": "GPT-6 Luna",
    "gpt-6-sol": "GPT-6 Sol",
    "gpt-6.1-sol": "GPT-6.1 Sol",
    "gpt-6.1-terra": "GPT-6.1 Terra",
    "gpt-6.2-astra": "GPT-6.2 Astra",
    "gpt-6.2-sol": "GPT-6.2 Sol",
    "gpt-6.3-astra": "GPT-6.3 Astra",
    "claude-haiku-4.5": "Claude Haiku 4.5",
    "claude-haiku-5.5": "Claude Haiku 5.5",
    "claude-sonnet-4": "Claude Sonnet 4",
    "claude-sonnet-4.6": "Claude Sonnet 4.6",
    "claude-opus-4.8": "Claude Opus 4.8",
    "claude-opus-5": "Claude Opus 5",
    "claude-opus-5.5": "Claude Opus 5.5",
    "claude-sonnet-5": "Claude Sonnet 5",
    "claude-sonnet-5.5": "Claude Sonnet 5.5",
    "claude-fable-5": "Claude Fable 5",
    "claude-fable-5.1": "Claude Fable 5.1",
    "claude-fable-5.2": "Claude Fable 5.2",
    "gemini-3.7-flash": "Gemini 3.7 Flash",
    "gemini-3.8-flash": "Gemini 3.8 Flash",
    "gemini-4-argon": "Gemini 4 Argon",
    "gemini-4-carbon": "Gemini 4 Carbon",
    "gemini-4-hydrogen": "Gemini 4 Hydrogen",
    "gemini-4-neon": "Gemini 4 Neon",
    "mai-code-1.1-flash": "MAI-Code-1.1-Flash",
    "mai-code-2": "MAI Code 2",
    "mai-code-2-flash": "MAI Code 2 Flash",
    "grok-4.5": "Grok 4.5",
    "grok-4.6": "Grok 4.6",
    "grok-4.7": "Grok 4.7",
    "kimi-k3": "Kimi K3",
  ]

  // Portkey ids are gateway paths. Keys are the last path part.
  static let portkey: [String: String] = [
    "deepseek-v4p1-flash-1017": "DeepSeek V4.1 Flash 1017",
    "deepseek-v4p1-flash-1214": "DeepSeek V4.1 Flash 1214",
    "glm-5p3-flash": "GLM 5.3 Flash",
    "global.amazon.ergo-1.0": "Amazon Ergo 1.0",
  ]

  // An id with no name shows as itself.
  public static func name(for modelID: String) -> String {
    bundled[modelID] ?? modelID
  }

  // A Portkey id with no name shows as its last path part, which is the whole id when it has no "/".
  public static func portkeyName(for modelID: String) -> String {
    let lastPathPart = modelID.split(separator: "/").last.map(String.init) ?? modelID
    return portkey[lastPathPart] ?? lastPathPart
  }
}
