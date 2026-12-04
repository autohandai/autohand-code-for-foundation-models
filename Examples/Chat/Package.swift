// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "Chat",
  platforms: [.macOS("27.0")],
  dependencies: [.package(name: "AutohandForFoundationModels", path: "../..")],
  targets: [
    .executableTarget(
      name: "Chat",
      dependencies: [
        .product(name: "AutohandForFoundationModels", package: "AutohandForFoundationModels")
      ])
  ]
)
