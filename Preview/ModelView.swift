import ModelCore
import SceneKit

/// Shows a model that the user turns, or a flat drawing that the user moves.
///
/// Quick Look forbids extension views to take the keyboard focus, and a click on a plain
/// `SCNView` takes it.
final class ModelView: SCNView {
    private var isFlat = false
    /// Where the cursor was at the last event of a drag that moves a drawing, in the window.
    private var dragPoint: NSPoint?

    override var acceptsFirstResponder: Bool { false }

    /// `scene` comes from `SceneBuilder.makeScene`. `model` is needed without its parts.
    func show(_ scene: SCNScene, of model: Model) {
        isFlat = model.drawing?.isFlat == true
        self.scene = scene
        pointOfView = scene.rootNode.childNode(withName: SceneBuilder.cameraNodeName, recursively: false)
        allowsCameraControl = true
        // The model is Z-up and is not centered at the origin. Set after `pointOfView`.
        let center = (model.boundsMin + model.boundsMax) / 2
        // For scrolling. A drag that moves a drawing is handled below: SceneKit moves it by a fixed
        // distance per point, whatever the zoom.
        defaultCameraController.interactionMode = isFlat ? .pan : .orbitTurntable
        defaultCameraController.worldUp = SCNVector3(0, 0, 1)
        defaultCameraController.target = SCNVector3(center.x, center.y, center.z)
    }

    override func mouseDown(with event: NSEvent) {
        guard isFlat else { return super.mouseDown(with: event) }
        defaultCameraController.stopInertia()
        dragPoint = event.locationInWindow
    }

    /// The point of the drawing under the cursor stays under it.
    override func mouseDragged(with event: NSEvent) {
        guard isFlat else { return super.mouseDragged(with: event) }
        guard let last = dragPoint, bounds.height > 0, let camera = pointOfView?.camera else { return }
        let point = event.locationInWindow
        dragPoint = point
        // The scale is half the height of the frame.
        let unitsPerPoint = 2 * camera.orthographicScale / bounds.height
        defaultCameraController.translateInCameraSpaceBy(
            x: Float((last.x - point.x) * unitsPerPoint), y: Float((last.y - point.y) * unitsPerPoint), z: 0)
    }

    override func mouseUp(with event: NSEvent) {
        guard isFlat else { return super.mouseUp(with: event) }
        dragPoint = nil
    }

    /// Two fingers on a trackpad turn the view in any interaction mode.
    override func rotate(with event: NSEvent) {
        if !isFlat { super.rotate(with: event) }
    }
}
