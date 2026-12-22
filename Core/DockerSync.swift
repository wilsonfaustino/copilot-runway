import Foundation
import Synchronization

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

public struct DockerEnvironment: Identifiable, Sendable {
  public let id: String
  public let name: String
  let project: String
  let container: String?
  var remoteUser: String?
  public var running: Bool { container != nil }
  public internal(set) var lastSync: Date?
  public internal(set) var issue: String?
  public internal(set) var agents: [SessionSource] = []
}

// Cancel a selection before removing its files. A late Docker response can never restore them.
public final class DockerRefresh: Sendable {
  private let cancelled = Mutex(false)

  public init() {}

  public func cancel() {
    cancelled.withLock { $0 = true }
  }

  public var isCancelled: Bool { cancelled.withLock { $0 } }

  func save(_ cache: ContainerCache, to url: URL) throws {
    let data = try JSONEncoder().encode(cache)
    try cancelled.withLock { stopped in
      guard !stopped else { return }
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try data.write(to: url, options: .atomic)
    }
  }
}

public struct DockerSync: Sendable {
  public private(set) var environments: [DockerEnvironment] = []
  public private(set) var usage: [ContainerUsage] = []
  public private(set) var issue: String?

  public init() {}

  private static let cacheDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appending(path: "CopilotRunway/Containers")

  private static func executable() -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let root = URL(filePath: home.pathComponents[0])
    let directories = [
      root.appending(path: "opt/homebrew/bin"), root.appending(path: "usr/local/bin"),
      root.appending(path: "usr/bin"),
      home.appending(path: ".docker/bin"), home.appending(path: ".rd/bin"),
      root.appending(path: "Applications/Docker.app/Contents/Resources/bin"),
    ]
    return directories.lazy.map { $0.appending(path: "docker").path }.first(where: FileManager.default.isExecutableFile(atPath:))
  }

  private final class Collector {
    static func script() throws -> String {
      #if SWIFT_PACKAGE
      let bundle = Bundle.module
      #else
      let bundle = Bundle(for: Collector.self)
      #endif
      guard let url = bundle.url(forResource: "container_usage", withExtension: "py") else {
        throw CocoaError(.fileNoSuchFile)
      }
      return try String(contentsOf: url, encoding: .utf8)
    }
  }

  static func collectorArguments(since: Date, cycle: Date, checkpoint: Int64, remoteUser: Bool = false) throws -> [String] {
    let script = try Collector.script()
    let tools = [TaskCategorizer.ompToolKinds, TaskCategorizer.openCodeToolKinds, TaskCategorizer.copilotToolKinds]
    let config: [String: Any] = [
      "remoteUser": remoteUser,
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

  // Isolate incompatible files so one changed schema cannot stop unrelated sessions.
  private struct Delta: Decodable {
    let files: [String: ContainerFile]
    let started: Int64
    let partial: Bool

    private enum Keys: CodingKey { case files, started, errors }
    private struct FileValue: Decodable {
      let file: ContainerFile?
      init(from decoder: Decoder) {
        file = try? ContainerFile(from: decoder)
      }
    }

    init(from decoder: Decoder) throws {
      let input = try decoder.container(keyedBy: Keys.self)
      started = try input.decode(Int64.self, forKey: .started)
      let errors = try input.decode([String].self, forKey: .errors)
      let values = try input.decode([String: FileValue].self, forKey: .files)
      files = values.compactMapValues(\.file)
      partial = !errors.isEmpty || files.count != values.count
    }
  }

  // Keep the selection across rebuilds, but never apply it to a different daemon or Compose service.
  private static let format = [
    ".ID", ".Names", ".State", #" .Label "com.docker.compose.project""#, #" .Label "com.docker.compose.service""#,
    #" .Label "com.docker.compose.container-number""#, #" .Label "devcontainer.local_folder""#,
    #" .Label "devcontainer.config_file""#, #"json (.Label "devcontainer.metadata")"#,
  ].map { "{{\($0)}}" }.joined(separator: "\t")

  private struct Metadata: Decodable {
    let remoteUser: String?

    static func user(_ label: String) -> String? {
      let decoder = JSONDecoder()
      // Docker quotes the label so tabs and newlines in its JSON cannot split a row.
      let raw = (try? decoder.decode(String.self, from: Data(label.utf8))) ?? label
      let data = Data(raw.utf8)
      if let layers = try? decoder.decode([Metadata].self, from: data) {
        return layers.compactMap(\.remoteUser).last
      }
      return (try? decoder.decode(Metadata.self, from: data))?.remoteUser
    }
  }

  static func discover(_ output: String, endpoint: String) -> [DockerEnvironment] {
    var results: [String: DockerEnvironment] = [:]
    for line in output.split(separator: "\n") {
      let fields = line.components(separatedBy: "\t")
      guard (8...9).contains(fields.count), validID(fields[0]) else { continue }
      let folder = (fields[6] as NSString).lastPathComponent
      var identity = fields[0]
      var project = fields[1]
      if !fields[3].isEmpty && !fields[4].isEmpty {
        identity = fields[3...5].joined(separator: "/")
        project = fields[3]
      } else if !folder.isEmpty {
        identity = fields[6...7].joined(separator: "/")
      }
      if !folder.isEmpty { project = folder }
      let id = SHA256.hash(data: Data((endpoint + "\n" + identity).utf8)).map { String(format: "%02x", $0) }.joined()
      if project.hasPrefix("infra-docker-") {
        project = String(project.dropFirst("infra-docker-".count)).replacingOccurrences(
          of: "-[0-9]+$", with: "", options: .regularExpression)
      }
      if results[id]?.running == true { continue }
      results[id] = DockerEnvironment(
        id: id, name: fields[1], project: project, container: fields[2] == "running" ? fields[0] : nil,
        remoteUser: fields.count == 9 ? Metadata.user(fields[8]) : nil)
    }
    return Array(results.values)
  }

  private static func validID(_ id: String) -> Bool {
    id.count == 64 && id.allSatisfy(\.isHexDigit)
  }

  public static func refresh(
    enabled: Bool, selected: [String: String], cycle: Date?, request: DockerRefresh = DockerRefresh()
  ) async -> DockerSync {
    let path = executable()
    return await refresh(enabled: enabled, selected: selected, cycle: cycle, directory: cacheDirectory, request: request) { arguments in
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

  public static func clearUnselected(keeping ids: Set<String>) -> String? {
    clearUnselected(keeping: ids, directory: cacheDirectory)
  }

  static func clearUnselected(keeping ids: Set<String>, directory: URL) -> String? {
    let fm = FileManager.default
    guard fm.fileExists(atPath: directory.path) else { return nil }
    var issue: String?
    let failure = "Could not clear saved container usage."
    guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return failure }
    for file in files where file.pathExtension == "json" {
      let id = file.deletingPathExtension().lastPathComponent
      if validID(id), !ids.contains(id) {
        do { try fm.removeItem(at: file) } catch { issue = failure }
      }
    }
    return issue
  }

  private mutating func discoverLocal(_ run: Run) async -> [String] {
    do {
      let context = try await run(["context", "inspect", "--format", "{{.Endpoints.docker.Host}}"])
      let endpoint = String(decoding: context, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      guard let url = URLComponents(string: endpoint), url.scheme == "unix", url.host == "",
        url.path.hasPrefix("/"), !endpoint.contains("\n")
      else {
        issue = "Choose a local Docker context with a Unix socket."
        return []
      }
      let host = ["--host", endpoint]
      let list = try await run(host + ["ps", "--all", "--no-trunc", "--format", Self.format])
      environments = Self.discover(String(decoding: list, as: UTF8.self), endpoint: endpoint)
      return host
    } catch {
      issue = "Docker is unavailable. Check the Docker CLI and local engine."
      return []
    }
  }

  static func refresh(
    enabled: Bool, selected: [String: String], cycle: Date?, directory: URL,
    request: DockerRefresh = DockerRefresh(), run: @escaping Run
  ) async -> DockerSync {
    var sync = DockerSync()
    guard !request.isCancelled else { return sync }
    sync.issue = clearUnselected(keeping: enabled ? Set(selected.keys) : [], directory: directory)
    guard enabled else { return sync }
    let host = await sync.discoverLocal(run)
    for (id, name) in selected where !sync.environments.contains(where: { $0.id == id }) {
      guard validID(id) else { continue }
      sync.environments.append(DockerEnvironment(id: id, name: name, project: name, container: nil, issue: "Unavailable"))
    }
    sync.environments.sort { $0.name < $1.name }
    guard let cycle else { return sync }
    let since = Runway.cycleStart(resetDate: cycle)
    for i in sync.environments.indices where selected[sync.environments[i].id] != nil {
      guard !request.isCancelled else { return DockerSync() }
      var env = sync.environments[i]
      let url = directory.appending(path: env.id + ".json")
      var cache = (try? JSONDecoder().decode(ContainerCache.self, from: Data(contentsOf: url))) ?? ContainerCache()
      cache.trim(since: since)
      if let container = env.container {
        do {
          // Bind mounts and native container files can have different clocks.
          let hostStart = Int64(Date.now.timeIntervalSince1970 * 1_000_000_000)
          let full = cache.containerID != container || cache.cycle != cycle || cache.checkpoint > hostStart
            || Date.now.timeIntervalSince(cache.lastFullSync ?? .distantPast) >= 86_400
          let args = try collectorArguments(since: since, cycle: cycle, checkpoint: full ? 0 : cache.checkpoint, remoteUser: env.remoteUser != nil)
          let user = env.remoteUser.map { ["--user", $0] } ?? []
          let output = try await run(host + ["exec"] + user + [container] + args)
          guard !request.isCancelled else { return DockerSync() }
          let delta = try JSONDecoder().decode(Delta.self, from: output)
          guard delta.started > 0 else { throw CocoaError(.fileReadCorruptFile) }
          cache.project = env.project
          cache.merge(delta.files)
          cache.trim(since: since)
          if delta.partial {
            env.issue = "Some sessions could not be read."
          } else {
            cache.containerID = container
            cache.lastSync = .now
            if full { cache.lastFullSync = .now }
            cache.cycle = cycle
            cache.checkpoint = max(0, min(hostStart, delta.started) - 2_000_000_000)
          }
          do {
            try request.save(cache, to: url)
          } catch {
            env.issue = "Could not save usage for offline access."
          }
        } catch is DecodingError {
          env.issue = "Unexpected session data from the container."
        } catch {
          env.issue = "Sync failed. Check the container user, Python 3 and SQLite support."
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
