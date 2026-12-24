// swift-tools-version: 5.10
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let native: [LinkerSetting] = [
  .unsafeFlags(["-L", root.appendingPathComponent("target/release").path]),
  .linkedLibrary("quick_bridge"),
]
let mac = "platforms/macos/"
let package = Package(
  name: "QuickAttach", platforms: [.macOS(.v14)],
  targets: [
    .systemLibrary(name: "Bridge", path: mac + "Bridge"),
    .target(name: "Shared", dependencies: ["Bridge"], path: mac + "Shared", linkerSettings: native),
    .executableTarget(name: "QuickAttach", dependencies: ["Shared", "Bridge"], path: mac + "App"),
    .executableTarget(name: "FixtureHost", path: "fixtures/host-macos"),
    .executableTarget(name: "Observer", path: mac + "Observer"),
    .executableTarget(name: "Lab", dependencies: ["Shared"], path: mac + "Lab"),
    .executableTarget(name: "SharedTests", dependencies: ["Shared"], path: mac + "Tests"),
  ]
)
