// From the repository root, with build/ present:
// swiftc -swift-version 6 App/Sources/Integrations/NowPlayingArtwork.swift scripts/checks/check-now-playing-artwork.swift -o build/ArtworkCheck && build/ArtworkCheck
import AppKit
import MediaPlayer

@main
struct ArtworkCheck {
    @MainActor static func main() {
        let context = CGContext(data: nil, width: 600, height: 450, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let source = NSImage(cgImage: context.makeImage()!, size: CGSize(width: 600, height: 450))
        // Exercise the same artwork object from multiple threads as MediaPlayer can.
        nonisolated(unsafe) let artwork = NowPlayingArtwork.make(source)!
        DispatchQueue.concurrentPerform(iterations: 256) { index in
            let width = [224, 0, 600, 1200][index % 4]
            let result = artwork.image(at: CGSize(width: width, height: width))!
            let expected = width == 224 ? CGSize(width: 224, height: 168) : CGSize(width: 600, height: 450)
            precondition(result.size == expected)
        }
        print("256 concurrent artwork requests passed")
    }
}
