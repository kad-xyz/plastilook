// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PlastiLookCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ModelCore", targets: ["ModelCore"]),
        .library(name: "StepFormat", targets: ["StepFormat"]),
        .library(name: "PlasticityFormat", targets: ["PlasticityFormat"]),
        .library(name: "PlasticityAdapter", targets: ["PlasticityAdapter"]),
        .library(name: "ThreeMFFormat", targets: ["ThreeMFFormat"]),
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
        // Reads `.plasticity` files. Stands alone: Foundation and simd only, not even `ModelCore`,
        // so it can be copied into another project as it is.
        .target(name: "PlasticityFormat"),
        // Must not depend on OpenCascade either.
        .target(name: "PlasticityAdapter", dependencies: ["ModelCore", "PlasticityFormat"]),
        // Nor on anything outside the system: Foundation and Compression only.
        .target(name: "ThreeMFFormat", dependencies: ["ModelCore"]),
        .testTarget(name: "ModelCoreTests", dependencies: ["ModelCore"]),
        .testTarget(
            name: "StepFormatTests",
            dependencies: ["ModelCore", "StepFormat"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "PlasticityFormatTests", dependencies: ["PlasticityFormat"]),
        // `PlasticityWriter.swift` is a link to the file in `PlasticityFormatTests`.
        .testTarget(name: "PlasticityAdapterTests", dependencies: ["ModelCore", "PlasticityAdapter"]),
        .testTarget(name: "ThreeMFFormatTests", dependencies: ["ThreeMFFormat", "ModelCore"]),
    ]
)
