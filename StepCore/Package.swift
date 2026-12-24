// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StepCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "StepCore", targets: ["StepCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/SecondMouseAU/OCCTSwift", exact: "4.1.0"),
    ],
    targets: [
        .target(
            name: "StepCore",
            dependencies: [.product(name: "OCCTSwift", package: "OCCTSwift")]
        ),
        .testTarget(
            name: "StepCoreTests",
            dependencies: ["StepCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
