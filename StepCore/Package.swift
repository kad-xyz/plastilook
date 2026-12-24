// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StepCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "StepCore", targets: ["StepCore"]),
    ],
    targets: [
        .target(name: "StepCore"),
        .testTarget(
            name: "StepCoreTests",
            dependencies: ["StepCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
