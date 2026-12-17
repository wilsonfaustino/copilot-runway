import CryptoKit
import Foundation

public struct DockerEnvironment: Identifiable, Sendable {
  public let id: String
  public let name: String
  let project: String
  let container: String?
  public var running: Bool { container != nil }
  public internal(set) var lastSync: Date?
  public internal(set) var issue: String?
  public internal(set) var agents: [SessionSource] = []
}

public struct DockerSync: Sendable {
  public private(set) var environments: [DockerEnvironment] = []
  public private(set) var usage: [ContainerUsage] = []
  public private(set) var issue: String?

  public init() {}

  private static let home = FileManager.default.homeDirectoryForCurrentUser.path
  private static let paths = [
    "/opt/homebrew/bin/docker", "/usr/local/bin/docker", home + "/.docker/bin/docker", home + "/.rd/bin/docker",
    "/Applications/Docker.app/Contents/Resources/bin/docker",
  ]
  private static let cacheDirectory = URL.applicationSupportDirectory.appending(path: "CopilotRunway/Containers")
  private final class Resource {}

  static func collectorArguments(since: Date, cycle: Date, checkpoint: Int64) throws -> [String] {
    guard let url = Bundle(for: Resource.self).url(forResource: "container_usage", withExtension: "py") else {
      throw CocoaError(.fileNoSuchFile)
    }
    let script = try String(contentsOf: url, encoding: .utf8)
    let tools = [TaskCategorizer.ompToolKinds, TaskCategorizer.openCodeToolKinds, TaskCategorizer.copilotToolKinds]
    let config: [String: Any] = [
      "tools": Set(tools.flatMap(\.keys)).sorted(), "review": TaskCategorizer.reviewCommands,
      "suffixes": TaskCategorizer.reviewToolSuffixes,
      "inline": OpenCodeSessionParser.toolCallQuery, "parts": OpenCodeSessionParser.partToolCallQuery,
      "parents": OpenCodeSessionParser.parentQuery,
      "messages": OpenCodeSessionParser.turnQuery(hasSessionTable: false, hasProjectTable: false),
      "sessions": OpenCodeSessionParser.turnQuery(hasSessionTable: true, hasProjectTable: false),
      "projects": OpenCodeSessionParser.turnQuery(hasSessionTable: true, hasProjectTable: true),
    ]
    let parameters = try JSONSerialization.data(withJSONObject: config)
    return [
      "python3", "-I", "-B", "-c", script, String(Int64(since.timeIntervalSince1970 * 1000)),
      String(Int64(cycle.timeIntervalSince1970 * 1000)), String(checkpoint), String(decoding: parameters, as: UTF8.self),
    ]
  }

  private struct Delta: Decodable {
    let files: [String: ContainerFile]
    let started: Int64
    let errors: [String]
  }

  // Keep the selection across rebuilds, but never apply it to a different daemon or Compose service.
  private static let format = [
    ".ID", ".Names", ".State", #" .Label "com.docker.compose.project""#, #" .Label "com.docker.compose.service""#,
    #" .Label "com.docker.compose.container-number""#, #" .Label "devcontainer.local_folder""#,
    #" .Label "devcontainer.config_file""#,
  ].map { "{{\($0)}}" }.joined(separator: "\t")

  static func discover(_ output: String, endpoint: String) -> [DockerEnvironment] {
    var results: [String: DockerEnvironment] = [:]
    for line in output.split(separator: "\n") {
      let fields = line.components(separatedBy: "\t")
      guard fields.count == 8, fields[0].count == 64, fields[0].allSatisfy(\.isHexDigit) else { continue }
      let compose = !fields[3].isEmpty && !fields[4].isEmpty
      let folder = (fields[6] as NSString).lastPathComponent
      let identity = compose ? fields[3...5].joined(separator: "/") :
        (folder.isEmpty ? fields[0] : fields[6...7].joined(separator: "/"))
      let id = SHA256.hash(data: Data((endpoint + "\n" + identity).utf8)).map { String(format: "%02x", $0) }.joined()
      var project = folder.isEmpty ? (compose ? fields[3] : fields[1]) : folder
      // Parallel checkouts of an infra-docker-<repo> stack share one project in the breakdown.
      if project.hasPrefix("infra-docker-") {
        project = String(project.dropFirst("infra-docker-".count)).replacingOccurrences(
          of: "-[0-9]+$", with: "", options: .regularExpression)
      }
      let running = fields[2] == "running"
      if results[id]?.running == true { continue }
      results[id] = DockerEnvironment(id: id, name: fields[1], project: project, container: running ? fields[0] : nil)
    }
    return Array(results.values)
  }

  public static func refresh(enabled: Bool, selected: [String: String], cycle: Date) async -> DockerSync {
    let path = paths.first(where: FileManager.default.isExecutableFile(atPath:))
    return await refresh(enabled: enabled, selected: selected, cycle: cycle, directory: cacheDirectory) { arguments in
      guard let path else { throw CocoaError(.fileNoSuchFile) }
      let result = try await GhRunner.run(
        path: path, arguments: arguments, readsStandardError: false,
        timeout: arguments.contains("exec") ? .seconds(20) : .seconds(4)
      )
      guard result.exitStatus == 0 else { throw CocoaError(.fileReadUnknown) }
      return result.standardOutput
    }
  }

  typealias Run = @Sendable ([String]) async throws -> Data

  static func refresh(
    enabled: Bool, selected: [String: String], cycle: Date, directory: URL, run: @escaping Run
  ) async -> DockerSync {
    var sync = DockerSync()
    let fm = FileManager.default
    // Only remove snapshots created by this feature.
    let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    for file in files where file.pathExtension == "json" {
      let id = file.deletingPathExtension().lastPathComponent
      if id.count == 64, id.allSatisfy(\.isHexDigit), !enabled || selected[id] == nil {
        do { try fm.removeItem(at: file) } catch { sync.issue = "Could not clear saved container usage." }
      }
    }
    guard enabled else { return sync }
    var host: [String] = []
    do {
      let context = try await run(["context", "inspect", "--format", "{{.Endpoints.docker.Host}}"])
      let endpoint = String(decoding: context, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      if endpoint.hasPrefix("unix:///"), !endpoint.contains("\n") {
        host = ["--host", endpoint]
        let list = try await run(host + ["ps", "--all", "--no-trunc", "--format", format])
        sync.environments = discover(String(decoding: list, as: UTF8.self), endpoint: endpoint)
      } else {
        sync.issue = "Choose a local Docker context with a Unix socket."
      }
    } catch {
      sync.issue = "Docker is unavailable. Check the Docker CLI and local engine."
    }
    for (id, name) in selected where !sync.environments.contains(where: { $0.id == id }) {
      guard id.count == 64, id.allSatisfy(\.isHexDigit) else { continue }
      sync.environments.append(DockerEnvironment(id: id, name: name, project: name, container: nil, issue: "Unavailable"))
    }
    sync.environments.sort { $0.name < $1.name }
    let since = Runway.cycleStart(resetDate: cycle)
    for i in sync.environments.indices where selected[sync.environments[i].id] != nil {
      var env = sync.environments[i]
      let url = directory.appending(path: env.id + ".json")
      let decoder = JSONDecoder()
      var cache = (try? decoder.decode(ContainerCache.self, from: Data(contentsOf: url))) ?? ContainerCache()
      cache.trim(since: since)
      if let container = env.container {
        do {
          let full = cache.cycle != cycle || Date.now.timeIntervalSince(cache.lastFullSync ?? .distantPast) >= 86_400
          let args = try collectorArguments(since: since, cycle: cycle, checkpoint: full ? 0 : cache.checkpoint)
          let output = try await run(host + ["exec", container] + args)
          let delta = try decoder.decode(Delta.self, from: output)
          guard delta.started > 0 else { throw CocoaError(.fileReadCorruptFile) }
          cache.project = env.project
          cache.files.merge(delta.files) { _, updated in updated }
          cache.trim(since: since)
          if delta.errors.isEmpty {
            cache.lastSync = .now
            if full { cache.lastFullSync = .now }
            cache.cycle = cycle
            cache.checkpoint = max(0, delta.started - 2_000_000_000)
          } else {
            env.issue = "Some sessions could not be read."
          }
          do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(cache).write(to: url, options: .atomic)
          } catch {
            env.issue = "Could not save usage for offline access."
          }
        } catch {
          env.issue = "Sync failed. Check Python 3 and SQLite support."
        }
      }
      env.lastSync = cache.lastSync
      env.agents = Set(cache.files.values.map(\.source)).sorted { $0.rawValue < $1.rawValue }
      sync.environments[i] = env
      sync.usage.append(ContainerUsage(id: env.id, project: cache.project ?? env.project, cache: cache))
    }
    return sync
  }
}
