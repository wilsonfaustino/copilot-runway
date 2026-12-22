// swift-tools-version: 6.2
import PackageDescription

// Builds Core and its tests without Xcode, for Linux. CopilotRunway.xcodeproj still builds the Mac app.
var coreDependencies: [Target.Dependency] = [
  .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))
]
var testDependencies: [Target.Dependency] = ["Core"]
var platformTargets: [Target] = []

#if os(Linux)
// The Apple SDK has a SQLite3 module. On Linux, this target gives libsqlite3 the same module name.
platformTargets.append(.systemLibrary(name: "SQLite3", path: "Linux/SQLite3", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]))
coreDependencies.append("SQLite3")
testDependencies.append("SQLite3")
#endif

let package = Package(
  name: "CopilotRunway",
  platforms: [.macOS(.v26)],
  products: [.library(name: "Core", targets: ["Core"]), .executable(name: "runway", targets: ["runway"])],
  dependencies: [.package(url: "https://github.com/apple/swift-crypto.git", from: "4.0.0")],
  targets: platformTargets + [
    .target(name: "Core", dependencies: coreDependencies, path: "Core", exclude: ["README.md"], resources: [.copy("container_usage.py")]),
    .executableTarget(name: "runway", dependencies: ["Core"], path: "CLI"),
    .testTarget(name: "CoreTests", dependencies: testDependencies, path: "CoreTests", exclude: ["Fixtures"]),
  ],
  swiftLanguageModes: [.v6]
)
