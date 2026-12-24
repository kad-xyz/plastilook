// Asks the system for a file's thumbnail, the way Finder does, and saves it as PNG.
// Usage: swift scripts/thumb-check.swift <file> <png>
// Exit code: 0 - saved, 1 - no thumbnail or an error, 2 - no answer in 60 seconds.
import CoreGraphics
import Dispatch
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func name(of type: QLThumbnailRepresentation.RepresentationType) -> String {
    switch type {
    case .icon: return "icon"
    case .lowQualityThumbnail: return "lowQualityThumbnail"
    case .thumbnail: return "thumbnail"
    @unknown default: return "unknown (\(type.rawValue))"
    }
}

func savePNG(_ image: CGImage, to url: URL) -> Bool {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination)
}

func requestThumbnail(of file: URL, savingTo png: URL) {
    let request = QLThumbnailGenerator.Request(
        fileAt: file,
        size: CGSize(width: 512, height: 512),
        scale: 2,
        representationTypes: .thumbnail)
    QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, error in
        guard let representation = representation else {
            fail("No thumbnail: \(error.map { String(describing: $0) } ?? "no error given")")
        }
        let image = representation.cgImage
        print("type: \(name(of: representation.type)), pixels: \(image.width) x \(image.height)")
        guard representation.type == .thumbnail else { fail("Not a thumbnail") }
        guard savePNG(image, to: png) else { fail("Cannot write \(png.path)") }
        exit(0)
    }
}

guard CommandLine.arguments.count == 3 else {
    fail("Usage: swift scripts/thumb-check.swift <file> <png>")
}
let file = URL(fileURLWithPath: CommandLine.arguments[1])
guard FileManager.default.isReadableFile(atPath: file.path) else {
    fail("Cannot read \(file.path)")
}

DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
    fail("No answer in 60 seconds", code: 2)
}
requestThumbnail(of: file, savingTo: URL(fileURLWithPath: CommandLine.arguments[2]))
dispatchMain()
