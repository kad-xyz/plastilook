import CoreGraphics
import Foundation
import ModelCore
import os
import QuickLookThumbnailing

final class ThumbnailProvider: QLThumbnailProvider {
    private static let log = Logger(subsystem: "local.steplook.app.thumbnail", category: "thumbnail")
    /// Finder asks for many files at once. The kernel reads one file at a time anyway,
    /// and one model in memory is enough.
    private static let jobs = SerialJobs<CGImage>(timeLimit: 30)

    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, (any Error)?) -> Void
    ) {
        let url = request.fileURL
        let size = request.maximumSize
        let scale = request.scale
        let completion = ReplyHandler(handler: handler)
        Self.jobs.submit { isAbandoned in
            Self.image(of: url, size: size, scale: scale, isCancelled: isAbandoned)
        } completion: { image in
            // Without a reply and an error Finder keeps the default icon.
            completion.handler(image.map { Self.reply(with: $0, size: size) }, nil)
        }
    }

    private static func image(
        of url: URL, size: CGSize, scale: CGFloat, isCancelled: @Sendable () -> Bool
    ) -> CGImage? {
        guard size.width > 0, size.height > 0, scale > 0 else { return nil }
        do {
            // The system chooses the extension by the type of the file, so this should not happen.
            guard let format = AppFormats.registry.format(for: url), format.providesThumbnails else {
                throw ModelError.wrongFormat
            }
            let model = try format.reader.load(url, options: .thumbnail, isCancelled: isCancelled)
            if isCancelled() { throw ModelError.cancelled }
            guard let image = ThumbnailRenderer.render(model, size: size, scale: scale) else {
                log.error("Rendering failed")
                return nil
            }
            return image
        } catch {
            log.notice("No thumbnail: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private static func reply(with image: CGImage, size: CGSize) -> QLThumbnailReply {
        QLThumbnailReply(contextSize: size, drawing: { (context: CGContext) -> Bool in
            draw(image, in: context)
        })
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
private struct ReplyHandler: @unchecked Sendable {
    let handler: (QLThumbnailReply?, (any Error)?) -> Void
}
