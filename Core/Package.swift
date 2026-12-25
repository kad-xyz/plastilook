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
        .library(name: "DrawingModel", targets: ["DrawingModel"]),
        .library(name: "DxfFormat", targets: ["DxfFormat"]),
        .library(name: "DwgFormat", targets: ["DwgFormat"]),
        .library(name: "DrawingRender", targets: ["DrawingRender"]),
        .library(name: "DxfAdapter", targets: ["DxfAdapter"]),
        .library(name: "DwgAdapter", targets: ["DwgAdapter"]),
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
        // A drawing in memory, whatever file it came from. Stands alone: Foundation and simd only,
        // not even `ModelCore`.
        .target(name: "DrawingModel"),
        // Reads `.dxf` files. Foundation and `DrawingModel` only, not even `ModelCore`.
        .target(name: "DxfFormat", dependencies: ["DrawingModel"]),
        // The DWG reader in Rust, from `Bridge/dwgbridge`. `make bridge` builds it; without it no target
        // of this package can be built.
        .binaryTarget(name: "DwgBridge", path: "Vendor/DwgBridge.xcframework"),
        // Turns `.dwg` files into the text of `.dxf` files. Foundation and `DwgBridge` only.
        .target(name: "DwgFormat", dependencies: ["DwgBridge"]),
        // Turns a drawing into a `Model`. Must not know any file format or depend on OpenCascade;
        // system frameworks only.
        .target(name: "DrawingRender", dependencies: ["DrawingModel", "ModelCore"]),
        // Must not depend on OpenCascade either.
        .target(
            name: "DxfAdapter",
            dependencies: ["ModelCore", "DrawingModel", "DxfFormat", "DrawingRender"]
        ),
        // Reads a drawing as DXF, by way of `DwgFormat`. Must not depend on OpenCascade either.
        .target(name: "DwgAdapter", dependencies: ["ModelCore", "DwgFormat", "DxfAdapter"]),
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
        .testTarget(name: "DrawingModelTests", dependencies: ["DrawingModel"]),
        .testTarget(name: "DxfFormatTests", dependencies: ["DxfFormat", "DrawingModel"]),
        .testTarget(
            name: "DwgFormatTests",
            dependencies: ["DwgFormat", "DxfFormat"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "DrawingRenderTests", dependencies: ["DrawingRender", "DrawingModel", "ModelCore"]),
        // `DxfText.swift` is a link to the file in `DxfFormatTests`.
        .testTarget(
            name: "DxfAdapterTests",
            dependencies: ["DrawingModel", "DrawingRender", "DxfAdapter", "DxfFormat", "ModelCore"]),
        // Uses the fixtures of `DwgFormatTests`.
        .testTarget(
            name: "DwgAdapterTests",
            dependencies: ["DwgAdapter", "DwgFormat", "DxfAdapter", "ModelCore"]),
    ]
)
