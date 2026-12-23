// swift-tools-version: 6.0
import Foundation
import PackageDescription

// libghostty is built by scripts/build-ghostty.mjs, not by SwiftPM. Without it
// only ProsperoKit and its tests exist, which is all that CI builds.
let ghostty = "\(Context.packageDirectory)/.ghostty"
let app: [Target] = !FileManager.default.fileExists(atPath: "\(ghostty)/libghostty.a") ? [] : [
  .target(
    name: "GhosttyC",
    publicHeadersPath: "include",
    linkerSettings: [
      .unsafeFlags(["\(ghostty)/libghostty.a"]),
      .linkedLibrary("c++"),
      .linkedFramework("Carbon"), .linkedFramework("Cocoa"), .linkedFramework("CoreGraphics"),
      .linkedFramework("CoreText"), .linkedFramework("CoreVideo"), .linkedFramework("IOSurface"),
      .linkedFramework("Metal"), .linkedFramework("QuartzCore"),
    ]
  ),
  .executableTarget(
    name: "Prospero",
    dependencies: ["ProsperoKit", "GhosttyC"],
    swiftSettings: [.unsafeFlags(["-Xcc", "-I\(ghostty)/include"])]
  ),
]

let package = Package(
  name: "Prospero",
  platforms: [.macOS(.v14)],
  targets: [
    .target(name: "NaClC"),
    .target(name: "ProsperoKit", dependencies: ["NaClC"]),
    .testTarget(name: "ProsperoKitTests", dependencies: ["ProsperoKit"]),
  ] + app
)
