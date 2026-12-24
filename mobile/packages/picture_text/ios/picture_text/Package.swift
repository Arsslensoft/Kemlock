// swift-tools-version:5.9

import PackageDescription

let package = Package(
  name: "picture_text",
  platforms: [
    .iOS("15.0")
  ],
  products: [
    .library(name: "picture-text", targets: ["picture_text"])
  ],
  dependencies: [
    .package(name: "FlutterFramework", path: "../FlutterFramework")
  ],
  targets: [
    .target(
      name: "picture_text",
      dependencies: [
        .product(name: "FlutterFramework", package: "FlutterFramework")
      ]
    )
  ]
)
