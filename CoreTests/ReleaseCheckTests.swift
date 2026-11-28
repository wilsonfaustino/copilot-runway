import Core
import Foundation
import Testing

let latestReleaseFixture = fixturesDirectory.appending(path: "releases/latest.json")

@Test func newerReleaseIsReported() {
  #expect(ReleaseCheck.newerVersion(latestTag: "0.1.2", currentVersion: "0.1.1") == "0.1.2")
  #expect(ReleaseCheck.newerVersion(latestTag: "1.0.0", currentVersion: "0.9.9") == "1.0.0")
}

@Test func sameReleaseIsNotAnUpdate() {
  #expect(ReleaseCheck.newerVersion(latestTag: "0.1.1", currentVersion: "0.1.1") == nil)
}

@Test func olderReleaseIsNotAnUpdate() {
  #expect(ReleaseCheck.newerVersion(latestTag: "0.1.0", currentVersion: "0.1.1") == nil)
  #expect(ReleaseCheck.newerVersion(latestTag: "0.9.9", currentVersion: "1.0.0") == nil)
}

@Test func leadingVIsStripped() {
  #expect(ReleaseCheck.newerVersion(latestTag: "v0.1.2", currentVersion: "0.1.1") == "0.1.2")
  #expect(ReleaseCheck.newerVersion(latestTag: "v0.1.1", currentVersion: "0.1.1") == nil)
}

@Test func missingComponentsCountAsZero() {
  #expect(ReleaseCheck.newerVersion(latestTag: "v0.2", currentVersion: "0.2.0") == nil)
  #expect(ReleaseCheck.newerVersion(latestTag: "v0.2.0", currentVersion: "0.2") == nil)
  #expect(ReleaseCheck.newerVersion(latestTag: "v0.2.1", currentVersion: "0.2") == "0.2.1")
  #expect(ReleaseCheck.newerVersion(latestTag: "v1", currentVersion: "0.9.9") == "1")
}

@Test func twoDigitComponentsCompareAsNumbers() {
  #expect(ReleaseCheck.newerVersion(latestTag: "v0.1.10", currentVersion: "0.1.9") == "0.1.10")
  #expect(ReleaseCheck.newerVersion(latestTag: "v0.1.9", currentVersion: "0.1.10") == nil)
}

@Test(arguments: ["", "v", "latest", "1..2", "1.a", "0.2.0-beta", "v+1.0", "-1.0", " 1.0", "1.0."])
func unparsableVersionIsNotAnUpdate(garbage: String) {
  #expect(ReleaseCheck.newerVersion(latestTag: garbage, currentVersion: "0.1.1") == nil)
  #expect(ReleaseCheck.newerVersion(latestTag: "v9.9.9", currentVersion: garbage) == nil)
}

@Test func decodesTagAndNotesFromReleaseFixture() throws {
  let data = try Data(contentsOf: latestReleaseFixture)
  let latestRelease = try #require(ReleaseCheck.latestRelease(from: data))
  #expect(latestRelease.tagName == "v0.1.2")
  #expect(latestRelease.body == "## Copilot Runway 0.1.2\n\nRequires macOS 26 (Tahoe) or later.\n")
}

@Test func releaseResponseNamesTheMacOSItNeeds() throws {
  let data = try Data(contentsOf: latestReleaseFixture)
  let status = try ReleaseCheck.releaseStatus(responseData: data, currentVersion: "0.1.1", systemMajorVersion: 25)
  #expect(status == .needsNewerMacOS(version: "0.1.2", requiredMajor: 26))
}

@Test func unparsableReleaseResponseThrows() {
  #expect(throws: URLError.self) {
    try ReleaseCheck.releaseStatus(responseData: Data("not json".utf8), currentVersion: "0.1.1", systemMajorVersion: 26)
  }
}

@Test func releaseWithoutTagNameDoesNotDecode() {
  #expect(ReleaseCheck.latestRelease(from: Data(#"{"name": "Copilot Runway 0.1.2"}"#.utf8)) == nil)
  #expect(ReleaseCheck.latestRelease(from: Data("not json".utf8)) == nil)
}

@Test func releaseWithoutNotesDecodes() throws {
  let latestRelease = try #require(ReleaseCheck.latestRelease(from: Data(#"{"tag_name": "v0.1.2", "body": null}"#.utf8)))
  #expect(latestRelease.tagName == "v0.1.2")
  #expect(latestRelease.body == nil)
}

let tahoeReleaseNotes = """
  ## Copilot Runway 1.6.0

  Requires macOS 26 (Tahoe) or later.

  sha256: 538c7cfa28ef6d2a73b7694ee5e8e0f84c052ccd31345f1262b7d724068143cb
  """

@Test func newerReleaseForThisMacIsOffered() {
  let status = ReleaseCheck.releaseStatus(
    latestTag: "v1.6.0", releaseNotes: tahoeReleaseNotes, currentVersion: "1.5.0", systemMajorVersion: 26
  )
  #expect(status == .newer(version: "1.6.0"))
}

@Test func releaseThatNeedsNewerMacOSIsNotOffered() {
  let releaseNotes = "## Copilot Runway 1.7.0\n\nRequires macOS 27 (Future) or later.\n"
  let status = ReleaseCheck.releaseStatus(
    latestTag: "v1.7.0", releaseNotes: releaseNotes, currentVersion: "1.6.0", systemMajorVersion: 26
  )
  #expect(status == .needsNewerMacOS(version: "1.7.0", requiredMajor: 27))
}

@Test func boldRequirementLineIsRead() {
  let releaseNotes = "**Requires macOS 15 (Sequoia) or later.** If you use macOS 14 (Sonoma), stay on 0.4.0."
  #expect(
    ReleaseCheck.releaseStatus(latestTag: "v0.5.0", releaseNotes: releaseNotes, currentVersion: "0.4.0", systemMajorVersion: 14)
      == .needsNewerMacOS(version: "0.5.0", requiredMajor: 15)
  )
  #expect(
    ReleaseCheck.releaseStatus(latestTag: "v0.5.0", releaseNotes: releaseNotes, currentVersion: "0.4.0", systemMajorVersion: 15)
      == .newer(version: "0.5.0")
  )
}

@Test func firstRequirementInTheNotesWins() {
  let releaseNotes = "Requires macOS 26 (Tahoe) or later. Versions up to 1.3.0 ran on macOS 15 (Sequoia)."
  #expect(
    ReleaseCheck.releaseStatus(latestTag: "v1.4.0", releaseNotes: releaseNotes, currentVersion: "1.3.0", systemMajorVersion: 15)
      == .needsNewerMacOS(version: "1.4.0", requiredMajor: 26)
  )
  #expect(
    ReleaseCheck.releaseStatus(latestTag: "v1.4.0", releaseNotes: releaseNotes, currentVersion: "1.3.0", systemMajorVersion: 26)
      == .newer(version: "1.4.0")
  )
}

@Test(arguments: [nil, "", "## Copilot Runway 0.4.0\n\nsha256: 1234", "Requires macOS Tahoe or later."])
func releaseWithoutRequirementIsOffered(releaseNotes: String?) {
  let status = ReleaseCheck.releaseStatus(
    latestTag: "v0.4.0", releaseNotes: releaseNotes, currentVersion: "0.3.0", systemMajorVersion: 14
  )
  #expect(status == .newer(version: "0.4.0"))
}

@Test func currentReleaseIsUpToDateWhateverItRequires() {
  let releaseNotes = "Requires macOS 27 (Future) or later."
  #expect(
    ReleaseCheck.releaseStatus(latestTag: "v1.6.0", releaseNotes: releaseNotes, currentVersion: "1.6.0", systemMajorVersion: 26)
      == .upToDate
  )
}

@Test func releaseRequestSendsNoAuthorizationHeader() {
  let request = ReleaseCheck.makeRequest()
  #expect(request.url?.absoluteString == "https://api.github.com/repos/wilsonfaustino/copilot-runway/releases/latest")
  #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
  #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
}
