import AppKit
import Metal
import SceneKit

public enum ThumbnailRenderer {
    /// The model, or the picture saved in its file if it has no parts; that one keeps its own
    /// proportions. `size` is in points. nil if there is nothing to show.
    public static func image(of model: Model, size: CGSize, scale: CGFloat) -> CGImage? {
        guard model.parts.isEmpty else { return render(model, size: size, scale: scale) }
        let side = (max(size.width, size.height) * scale).rounded()
        return model.fallbackImage.flatMap { SavedPicture.image($0, maxSide: Int(exactly: side) ?? 0) }
    }

    /// `size` is in points. The background is transparent, or white for a drawing:
    /// thin lines alone are lost on a dark window. nil if rendering failed.
    /// May be called on any thread.
    public static func render(_ model: Model, size: CGSize, scale: CGFloat) -> CGImage? {
        let pixels = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        guard pixels.width >= 1, pixels.height >= 1, let device = MTLCreateSystemDefaultDevice() else { return nil }

        let scene = SceneBuilder.makeScene(model, appearance: .light)
        scene.background.contents = model.drawing == nil
            ? NSColor.clear : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        SceneBuilder.fitCamera(in: scene, to: model, aspect: pixels.width / pixels.height)

        let renderer = SCNRenderer(device: device)
        renderer.scene = scene
        renderer.pointOfView = scene.rootNode.childNode(withName: SceneBuilder.cameraNodeName, recursively: false)
        let image = renderer.snapshot(atTime: 0, with: pixels, antialiasingMode: .multisampling4X)
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
