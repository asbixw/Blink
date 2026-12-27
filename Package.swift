// swift-tools-version:6.0
import PackageDescription
let package = Package(
  name: "Blink", platforms: [.macOS(.v15)],
  targets: [
    .target(name: "CScan", cSettings: [.unsafeFlags(["-O3"])]),
    .target(name: "BlinkCore", dependencies: ["CScan"], swiftSettings: [.swiftLanguageMode(.v5)], linkerSettings: [.linkedLibrary("sqlite3")]),
    .executableTarget(name: "Blink", dependencies: ["BlinkCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    // Swift Testing macros need full Xcode; this runner works with Command Line Tools alone.
    .executableTarget(name: "BlinkTests", dependencies: ["BlinkCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
  ])
