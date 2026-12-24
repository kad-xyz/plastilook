import CoreGraphics
import Foundation
import os
import QuickLookThumbnailing
import StepCore

final class ThumbnailProvider: QLThumbnailProvider {
    /// Finder asks for many files at once. The kernel reads one file at a time anyway,
    /// and one model in memory is enough.
    private static let queue = DispatchQueue(
        label: "local.steplook.app.thumbnail.render", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private static let log = Logger(subsystem: "local.steplook.app.thumbnail", category: "thumbnail")
    /// Seconds for one file, not counting the time in the queue.
    private static let timeLimit: TimeInterval = 30

    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, (any Error)?) -> Void
    ) {
        let url = request.fileURL
        let size = request.maximumSize
        let scale = request.scale
        let completion = Completion(handler: handler)
        Self.queue.async {
            // Without a reply and an error Finder keeps the default icon.
            completion.handler(Self.reply(for: url, size: size, scale: scale), nil)
        }
    }

    private static func reply(for url: URL, size: CGSize, scale: CGFloat) -> QLThumbnailReply? {
        guard size.width > 0, size.height > 0, scale > 0 else { return nil }
        let deadline = Date(timeIntervalSinceNow: timeLimit)
        do {
            let model = try StepLoader.load(url, options: .thumbnail, isCancelled: { Date() > deadline })
            guard let image = ThumbnailRenderer.render(model, size: size, scale: scale) else {
                log.error("Rendering failed")
                return nil
            }
            return QLThumbnailReply(contextSize: size, drawing: { (context: CGContext) -> Bool in
                draw(image, in: context)
            })
        } catch {
            log.notice("No thumbnail: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Draws the image centered, as large as fits.
    private static func draw(_ image: CGImage, in context: CGContext) -> Bool {
        // The context is `scale` times larger than the requested size. Going through device space
        // gives the whole bitmap whether or not the scale is already in the context's matrix.
        let bounds = context.convertToUserSpace(
            CGRect(x: 0, y: 0, width: context.width, height: context.height))
        let width = CGFloat(image.width), height = CGFloat(image.height)
        guard width > 0, height > 0, bounds.width > 0, bounds.height > 0 else { return false }

        let factor = min(bounds.width / width, bounds.height / height)
        let fitted = CGSize(width: width * factor, height: height * factor)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(
            x: bounds.midX - fitted.width / 2,
            y: bounds.midY - fitted.height / 2,
            width: fitted.width,
            height: fitted.height))
        return true
    }
}

/// The handler may be called on any thread, but its type does not say so.
private struct Completion: @unchecked Sendable {
    let handler: (QLThumbnailReply?, (any Error)?) -> Void
}
