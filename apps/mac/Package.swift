// swift-tools-version: 6.0
import Foundation
import PackageDescription

// libghostty is built by scripts/build-ghostty.mjs, not by SwiftPM.
let ghostty = "\(Context.packageDirectory)/.ghostty"

let package = Package(
  name: "Prospero",
  platforms: [.macOS(.v14)],
  targets: [
    .target(name: "ProsperoKit"),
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
    .testTarget(name: "ProsperoKitTests", dependencies: ["ProsperoKit"]),
  ]
)
