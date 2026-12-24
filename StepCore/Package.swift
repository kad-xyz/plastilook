// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StepCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ModelCore", targets: ["ModelCore"]),
        .library(name: "StepFormat", targets: ["StepFormat"]),
    ],
    dependencies: [
        .package(url: "https://github.com/SecondMouseAU/OCCTSwift", exact: "4.1.0"),
    ],
    targets: [
        // Everything that does not depend on a file format. Must not depend on OpenCascade.
        .target(name: "ModelCore"),
        .target(
            name: "StepFormat",
            dependencies: ["ModelCore", .product(name: "OCCTSwift", package: "OCCTSwift")]
        ),
        .testTarget(name: "ModelCoreTests", dependencies: ["ModelCore"]),
        .testTarget(
            name: "StepFormatTests",
            dependencies: ["ModelCore", "StepFormat"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
