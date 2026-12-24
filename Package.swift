// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PlasticityFormat",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "PlasticityFormat", targets: ["PlasticityFormat"])
    ],
    targets: [
        .target(name: "PlasticityFormat"),
        .testTarget(name: "PlasticityFormatTests", dependencies: ["PlasticityFormat"])
    ]
)
