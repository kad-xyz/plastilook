import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The picture of the model that some formats keep in the file.
public enum SavedPicture {
    private static let sides = 1...4096

    /// Whether this is a PNG with one picture of a reasonable size. Reads the headers only.
    public static func isUsable(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return false }
        return sides.contains(width) && sides.contains(height)
    }
}
