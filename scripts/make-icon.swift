// Draws the app icon: a grey isometric cube on a light rounded square.
//
// Usage: swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
//
// Writes icon_16.png … icon_1024.png and Contents.json into the given folder.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func grey(_ white: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [white, white, white, alpha])!
}

/// Everything is laid out on a 1024 pt canvas and scaled to the pixel size.
func drawIcon(pixels: Int) -> CGImage {
    let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)

    // Plate: 824 pt square with a soft shadow, then a light vertical gradient.
    let plate = CGPath(
        roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
        cornerWidth: 185, cornerHeight: 185, transform: nil
    )
    context.saveGState()
    // Shadow offset and blur ignore the current transform, so scale them by hand.
    context.setShadow(
        offset: CGSize(width: 0, height: -10 * scale), blur: 24 * scale, color: grey(0, 0.3)
    )
    context.setFillColor(grey(0.95))
    context.addPath(plate)
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(plate)
    context.clip()
    let gradient = CGGradient(
        colorsSpace: space, colors: [grey(0.99), grey(0.88)] as CFArray, locations: [0, 1]
    )!
    context.drawLinearGradient(
        gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: []
    )
    context.restoreGState()

    // Cube: a regular hexagon around the centre, split into three rhombi.
    let centre = CGPoint(x: 512, y: 512)
    let edge: CGFloat = 270
    let dx = edge * CGFloat(3).squareRoot() / 2
    let top = CGPoint(x: centre.x, y: centre.y + edge)
    let bottom = CGPoint(x: centre.x, y: centre.y - edge)
    let upperLeft = CGPoint(x: centre.x - dx, y: centre.y + edge / 2)
    let upperRight = CGPoint(x: centre.x + dx, y: centre.y + edge / 2)
    let lowerLeft = CGPoint(x: centre.x - dx, y: centre.y - edge / 2)
    let lowerRight = CGPoint(x: centre.x + dx, y: centre.y - edge / 2)

    let faces: [([CGPoint], CGColor)] = [
        ([top, upperRight, centre, upperLeft], grey(0.78)),
        ([upperLeft, centre, bottom, lowerLeft], grey(0.58)),
        ([centre, upperRight, lowerRight, bottom], grey(0.42)),
    ]
    context.setLineJoin(.round)
    context.setLineWidth(12)
    context.setStrokeColor(grey(0.22))
    for (points, color) in faces {
        context.addLines(between: points)
        context.closePath()
        context.setFillColor(color)
        context.drawPath(using: .fillStroke)
    }

    return context.makeImage()!
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <AppIcon.appiconset>\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

for pixels in [16, 32, 64, 128, 256, 512, 1024] {
    let url = folder.appendingPathComponent("icon_\(pixels).png")
    let destination = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil
    )!
    CGImageDestinationAddImage(destination, drawIcon(pixels: pixels), nil)
    guard CGImageDestinationFinalize(destination) else {
        fatalError("cannot write \(url.path)")
    }
}

var entries: [String] = []
for points in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        entries.append("""
            {
              "filename" : "icon_\(points * factor).png",
              "idiom" : "mac",
              "scale" : "\(factor)x",
              "size" : "\(points)x\(points)"
            }
        """)
    }
}
let contents = """
{
  "images" : [
\(entries.joined(separator: ",\n"))
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}

"""
try contents.write(
    to: folder.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8
)
