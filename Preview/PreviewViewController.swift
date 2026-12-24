import Cocoa
import ModelCore
import Quartz
import SceneKit

final class PreviewViewController: NSViewController, QLPreviewingController {
    /// In the language chosen in the app, read again for every file.
    private var strings: UIStrings = .english
    private let loader = PreviewLoader()

    /// The file being loaded; nil once its model or an error is shown.
    private var loadingURL: URL?
    private var isInterrupted = false
    /// The model has no parts and no picture: the scene holds its own copy of them, and Finder keeps controllers
    /// of files that are no longer shown.
    private var shown: (bounds: Model, scene: SCNScene)?

    // MARK: - View

    override func loadView() {
        let root = PreviewRootView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        root.onLayout = { [weak self] in self?.fitCamera() }
        root.onAppearanceChange = { [weak self] in self?.applyAppearance() }
        view = root
        preferredContentSize = root.frame.size
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // The same view may come back without a new request; do not leave it loading forever.
        guard isInterrupted, let url = loadingURL else { return }
        // The format may have been switched off in the meantime.
        if AppFormats.isSwitchedOff(url) { reset() } else { startLoading(url) }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        loader.cancel()
        isInterrupted = loadingURL != nil
    }

    // MARK: - QLPreviewingController

    /// Answers at once, so that Quick Look shows our own indicator while the file is read.
    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        if AppFormats.isSwitchedOff(url) {
            // The controller may still be busy with another file, or show it.
            reset()
            // Quick Look then shows its ordinary panel with the icon, without the text of the error.
            return handler(CocoaError(.featureUnsupported))
        }
        strings = .forLanguage(LanguageSetting.current())
        startLoading(url)
        handler(nil)
    }

    private func startLoading(_ url: URL) {
        loader.cancel()
        loadingURL = url
        isInterrupted = false
        showLoading()
        loader.load(url) { [weak self] result in
            guard let self else { return }
            self.loadingURL = nil
            switch result {
            case .success(let model): self.showModel(model)
            case .failure(let error): self.showError(error)
            }
        }
    }

    // MARK: - States

    private func showLoading() {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.isIndeterminate = true
        spinner.startAnimation(nil)
        showCentered([spinner, message(strings.loading)])
    }

    private func showError(_ error: ModelError) {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 40, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        showCentered([icon, message(error.message(strings))])
    }

    /// The picture saved in the file, in place of a model without parts.
    private func showSavedImage(of model: Model) {
        let reason = model.fallbackReason ?? .empty
        guard let image = model.fallbackImage.flatMap(NSImage.init(data:)), image.size.width > 0, image.size.height > 0 else {
            return showError(reason.error)
        }
        let picture = NSImageView(image: image)
        picture.imageScaling = .scaleProportionallyDown
        // The picture shrinks with the view, but does not grow above its own size.
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            picture.setContentCompressionResistancePriority(.defaultLow, for: axis)
        }
        showCentered([picture, message(strings.savedPreviewNote(reason))])
        NSLayoutConstraint.activate([
            picture.widthAnchor.constraint(
                equalTo: picture.heightAnchor, multiplier: image.size.width / image.size.height),
            picture.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
            picture.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, constant: -80),
        ])
    }

    private func showModel(_ model: Model) {
        guard !model.parts.isEmpty else { return showSavedImage(of: model) }
        let scene = SceneBuilder.makeScene(model, appearance: appearance)
        clear()
        var bounds = model
        bounds.parts = []
        bounds.fallbackImage = nil
        shown = (bounds, scene)
        fitCamera()

        let sceneView = ModelView(frame: view.bounds)
        sceneView.antialiasingMode = .multisampling4X
        sceneView.scene = scene
        sceneView.pointOfView = scene.rootNode.childNode(
            withName: SceneBuilder.cameraNodeName, recursively: false)
        sceneView.allowsCameraControl = true
        // The model is Z-up and is not centered at the origin. Set after `pointOfView`.
        let center = (model.boundsMin + model.boundsMax) / 2
        let controller = sceneView.defaultCameraController
        controller.interactionMode = .orbitTurntable
        controller.worldUp = SCNVector3(0, 0, 1)
        controller.target = SCNVector3(center.x, center.y, center.z)

        let badge = InfoBadge(lines: ModelInfo.lines(model, strings))

        sceneView.translatesAutoresizingMaskIntoConstraints = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(sceneView)
        view.addSubview(badge)
        NSLayoutConstraint.activate([
            sceneView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sceneView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            sceneView.topAnchor.constraint(equalTo: view.topAnchor),
            sceneView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            badge.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            badge.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
    }

    private func showCentered(_ views: [NSView]) {
        clear()
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }

    private func message(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.textColor = .secondaryLabelColor
        return label
    }

    /// Back to an empty view without a file.
    private func reset() {
        loader.cancel()
        loadingURL = nil
        isInterrupted = false
        clear()
    }

    private func clear() {
        shown = nil
        view.subviews.forEach { $0.removeFromSuperview() }
    }

    // MARK: - Scene upkeep

    private var appearance: SceneAppearance {
        view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    private func applyAppearance() {
        guard let shown else { return }
        SceneBuilder.apply(appearance, to: shown.scene)
    }

    /// Keeps the whole model in a view of any shape. Has no effect once the user has turned
    /// the model: from then on the view draws with its own copy of the camera.
    private func fitCamera() {
        guard let shown, view.bounds.height > 0 else { return }
        SceneBuilder.fitCamera(
            in: shown.scene, to: shown.bounds, aspect: Double(view.bounds.width / view.bounds.height))
    }
}

/// Reports the changes the controller has no callbacks for.
private final class PreviewRootView: NSView {
    var onLayout: (() -> Void)?
    var onAppearanceChange: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

/// Quick Look forbids extension views to take the keyboard focus, and a click on a plain
/// `SCNView` takes it.
private final class ModelView: SCNView {
    override var acceptsFirstResponder: Bool { false }
}

/// Lines of text on a translucent plate.
private final class InfoBadge: NSVisualEffectView {
    init(lines: [String]) {
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true

        let labels = lines.map { line in
            let label = NSTextField(labelWithString: line)
            label.font = .systemFont(ofSize: 11)
            return label
        }
        let stack = NSStackView(views: labels)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// A drag that starts on the badge turns the model too.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
