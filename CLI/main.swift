import Core
import Foundation

let helpText = """
  Usage: runway

  Shows your GitHub Copilot AI credits: used and left, average daily burn, projected run-out date,
  and the top models and kinds of work in your local agent sessions.

  It needs the GitHub CLI, logged in with: gh auth login
  Local only. No telemetry. The only network call goes to api.github.com.
  """

func printError(_ text: String) {
  FileHandle.standardError.write(Data((text + "\n").utf8))
}

switch Array(CommandLine.arguments.dropFirst()) {
case []:
  break
case ["--help"], ["-h"]:
  print(helpText)
  exit(0)
default:
  printError(helpText)
  // 2 is the usual exit status for wrong arguments.
  exit(2)
}

do throws(CopilotUsageError) {
  let usage = try await CopilotUsageClient.fetchCurrentUsage(previous: nil).usage
  let sessions = SessionCredits.load(since: Runway.cycleStart(resetDate: usage.resetDate), now: .now)
  print(QuotaSummary.text(usage: usage, now: .now, modelCredits: sessions.byModel, categoryCredits: sessions.byCategory))
  if let warning = sessions.warning { printError(warning) }
} catch {
  printError(error.message)
  exit(1)
}
