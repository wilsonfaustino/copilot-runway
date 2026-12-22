import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Asks GitHub for the latest public release. The repository is public, so the request has no
// Authorization header and never reads the gh token.
public enum ReleaseCheck {
  static let latestReleaseURL = URL(string: "https://api.github.com/repos/wilsonfaustino/copilot-runway/releases/latest")!
  public static let upgradeCommand = "brew upgrade --cask copilot-runway"

  // Throws on any network, status or decode failure, so the caller can keep its last result.
  public static func fetchReleaseStatus(currentVersion: String, systemMajorVersion: Int) async throws -> ReleaseStatus {
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    let (data, response) = try await session.data(for: makeRequest())
    guard let httpResponse = response as? HTTPURLResponse, (200..<300).contains(httpResponse.statusCode) else {
      throw URLError(.badServerResponse)
    }
    return try releaseStatus(responseData: data, currentVersion: currentVersion, systemMajorVersion: systemMajorVersion)
  }

  public static func makeRequest() -> URLRequest {
    var request = URLRequest(url: latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    return request
  }

  public static func latestRelease(from data: Data) -> LatestRelease? {
    try? JSONDecoder().decode(LatestRelease.self, from: data)
  }

  public static func releaseStatus(responseData: Data, currentVersion: String, systemMajorVersion: Int) throws -> ReleaseStatus {
    guard let latestRelease = latestRelease(from: responseData) else { throw URLError(.cannotParseResponse) }
    return releaseStatus(
      latestTag: latestRelease.tagName,
      releaseNotes: latestRelease.body,
      currentVersion: currentVersion,
      systemMajorVersion: systemMajorVersion
    )
  }

  // A release whose notes have no "Requires macOS N" line counts as installable, because
  // releases up to 0.4.0 have no such line.
  public static func releaseStatus(
    latestTag: String, releaseNotes: String?, currentVersion: String, systemMajorVersion: Int
  ) -> ReleaseStatus {
    guard let newerVersion = newerVersion(latestTag: latestTag, currentVersion: currentVersion) else { return .upToDate }
    if let requiredMajor = releaseNotes.flatMap(requiredMacOSMajor), requiredMajor > systemMajorVersion {
      return .needsNewerMacOS(version: newerVersion, requiredMajor: requiredMajor)
    }
    return .newer(version: newerVersion)
  }

  // Release notes say "Requires macOS 26 (Tahoe) or later." The first match wins, because
  // later sentences can name older macOS versions.
  static func requiredMacOSMajor(releaseNotes: String) -> Int? {
    guard let match = releaseNotes.firstMatch(of: #/Requires macOS (\d+)/#) else { return nil }
    return Int(match.1)
  }

  // Returns the tag without its leading "v" when it is newer than the current version.
  // A version that does not parse never counts as an update.
  public static func newerVersion(latestTag: String, currentVersion: String) -> String? {
    guard
      compareVersions(currentVersion, latestTag) == .orderedAscending,
      let latestComponents = versionComponents(latestTag)
    else { return nil }
    return latestComponents.map(String.init).joined(separator: ".")
  }

  // Nil when either version does not parse.
  static func compareVersions(_ leftVersion: String, _ rightVersion: String) -> ComparisonResult? {
    guard
      let leftComponents = versionComponents(leftVersion),
      let rightComponents = versionComponents(rightVersion)
    else { return nil }
    let componentCount = max(leftComponents.count, rightComponents.count)
    // Missing components count as 0, so 0.2 and 0.2.0 are the same version.
    let paddedLeft = leftComponents + Array(repeating: 0, count: componentCount - leftComponents.count)
    let paddedRight = rightComponents + Array(repeating: 0, count: componentCount - rightComponents.count)
    if paddedLeft == paddedRight { return .orderedSame }
    return paddedLeft.lexicographicallyPrecedes(paddedRight) ? .orderedAscending : .orderedDescending
  }

  // Int(_:) accepts "+1" and "-0", so every character must be an ASCII digit.
  static func versionComponents(_ version: String) -> [Int]? {
    let trimmedVersion = version.hasPrefix("v") ? String(version.dropFirst()) : version
    let parts = trimmedVersion.split(separator: ".", omittingEmptySubsequences: false)
    var components: [Int] = []
    for part in parts {
      guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }), let component = Int(part) else { return nil }
      components.append(component)
    }
    return components
  }
}

public enum ReleaseStatus: Equatable, Sendable {
  case upToDate
  case newer(version: String)
  case needsNewerMacOS(version: String, requiredMajor: Int)
}

public struct LatestRelease: Decodable {
  public let tagName: String
  public let body: String?

  enum CodingKeys: String, CodingKey {
    case tagName = "tag_name"
    case body
  }
}
