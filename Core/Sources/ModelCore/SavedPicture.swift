import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The picture of the model that some formats keep in the file.
public enum SavedPicture {
    private static let sides = 1...4096

    /// Whether this is a PNG or BMP with one picture of a reasonable size. Reads the headers only.
    public static func isUsable(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.png, .bmp].map(\.identifier).contains(type),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return false }
        return sides.contains(width) && sides.contains(height)
    }

    /// The picture with its proportions, neither side longer than `maxSide` pixels. A smaller one
    /// keeps its size. nil if the picture cannot be read.
    public static func image(_ data: Data, maxSide: Int) -> CGImage? {
        guard maxSide > 0, isUsable(data), let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
