// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PlastiLookCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ModelCore", targets: ["ModelCore"]),
        .library(name: "StepFormat", targets: ["StepFormat"]),
        .library(name: "PlasticityAdapter", targets: ["PlasticityAdapter"]),
        .library(name: "ThreeMFFormat", targets: ["ThreeMFFormat"]),
    ],
    dependencies: [
        .package(url: "https://github.com/SecondMouseAU/OCCTSwift", exact: "4.1.0"),
        .package(path: "../../plasticity-format"),
    ],
    targets: [
        // Everything that does not depend on a file format. Must not depend on OpenCascade.
        .target(name: "ModelCore"),
        .target(
            name: "StepFormat",
            dependencies: ["ModelCore", .product(name: "OCCTSwift", package: "OCCTSwift")]
        ),
        // Must not depend on OpenCascade either.
        .target(
            name: "PlasticityAdapter",
            dependencies: ["ModelCore", .product(name: "PlasticityFormat", package: "plasticity-format")]
        ),
        // Nor on anything outside the system: Foundation and Compression only.
        .target(name: "ThreeMFFormat", dependencies: ["ModelCore"]),
        .testTarget(name: "ModelCoreTests", dependencies: ["ModelCore"]),
        .testTarget(
            name: "StepFormatTests",
            dependencies: ["ModelCore", "StepFormat"],
            resources: [.copy("Fixtures")]
        ),
        // `PlasticityWriter.swift` is a link to the file in the tests of `plasticity-format`.
        .testTarget(name: "PlasticityAdapterTests", dependencies: ["ModelCore", "PlasticityAdapter"]),
        .testTarget(name: "ThreeMFFormatTests", dependencies: ["ThreeMFFormat", "ModelCore"]),
    ]
)
