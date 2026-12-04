// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "AutohandForFoundationModels",
  platforms: [.macOS("27.0"), .iOS("27.0"), .visionOS("27.0"), .watchOS("27.0")],
  products: [
    .library(name: "AutohandForFoundationModels", targets: ["AutohandForFoundationModels"])
  ],
  dependencies: [
    .package(url: "https://github.com/autohandai/code-agent-sdk-swift.git", from: "0.2.0")
  ],
  targets: [
    .target(
      name: "AutohandForFoundationModels",
      dependencies: [.product(name: "AutohandInference", package: "code-agent-sdk-swift")]),
    .testTarget(
      name: "AutohandForFoundationModelsTests", dependencies: ["AutohandForFoundationModels"]),
  ]
)
