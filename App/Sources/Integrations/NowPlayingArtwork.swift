import AppKit
import MediaPlayer

enum NowPlayingArtwork {
    /// MediaPlayer can request artwork concurrently, away from the main actor.
    /// Share only immutable pixels with it, never the library's cached NSImage.
    @MainActor
    static func make(_ image: NSImage) -> MPMediaItemArtwork? {
        guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return make(pixels)
    }

    private static func make(_ pixels: CGImage) -> MPMediaItemArtwork {
        let bounds = CGSize(width: pixels.width, height: pixels.height)
        return MPMediaItemArtwork(boundsSize: bounds) { @Sendable size in
            let scale = min(size.width / bounds.width, size.height / bounds.height)
            guard size.width.isFinite, size.height.isFinite, scale > 0, scale < 1,
                  let context = CGContext(data: nil, width: max(1, Int(bounds.width * scale)),
                                          height: max(1, Int(bounds.height * scale)), bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return NSImage(cgImage: pixels, size: bounds) }
            let target = CGSize(width: context.width, height: context.height)
            context.draw(pixels, in: CGRect(origin: .zero, size: target))
            return NSImage(cgImage: context.makeImage() ?? pixels, size: target)
        }
    }
}
