// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "FolderKit",
  defaultLocalization: "en",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "FolderKit", targets: ["FolderKit"])
  ],
  targets: [
    .target(name: "FolderKit", resources: [.process("Resources")], swiftSettings: [.defaultIsolation(MainActor.self)]),
    .testTarget(name: "FolderKitTests", dependencies: ["FolderKit"], swiftSettings: [.defaultIsolation(MainActor.self)])
  ],
  swiftLanguageModes: [.v6]
)
