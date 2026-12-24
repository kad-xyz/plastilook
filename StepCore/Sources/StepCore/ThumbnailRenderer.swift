import AppKit
import Metal
import SceneKit

public enum ThumbnailRenderer {
    /// `size` is in points. The background is transparent; nil if rendering failed.
    /// May be called on any thread.
    public static func render(_ model: Model, size: CGSize, scale: CGFloat) -> CGImage? {
        let pixels = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        guard pixels.width >= 1, pixels.height >= 1, let device = MTLCreateSystemDefaultDevice() else { return nil }

        let scene = SceneBuilder.makeScene(model, appearance: .light)
        scene.background.contents = NSColor.clear
        SceneBuilder.fitCamera(in: scene, to: model, aspect: pixels.width / pixels.height)

        let renderer = SCNRenderer(device: device)
        renderer.scene = scene
        renderer.pointOfView = scene.rootNode.childNode(withName: SceneBuilder.cameraNodeName, recursively: false)
        let image = renderer.snapshot(atTime: 0, with: pixels, antialiasingMode: .multisampling4X)
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
