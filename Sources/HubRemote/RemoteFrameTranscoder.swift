internal import CoreGraphics
internal import Foundation
internal import ImageIO

/// A screencast frame for the phone: JPEG, which is several times smaller than the daemon's PNG.
struct RemoteJPEGFrame: Sendable, Equatable {
    var jpeg: Data
    var pixelWidth: Int
    var pixelHeight: Int
}

enum RemoteFrameTranscoder {
    static let defaultQuality = 0.65

    /// The PNG as JPEG at `quality` (0 to 1). Nil when the bytes are not an image.
    static func jpeg(fromPNG png: Data, quality: Double = defaultQuality) -> RemoteJPEGFrame? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let output = NSMutableData()
        let type = "public.jpeg" as CFString
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, type, 1, nil) else {
            return nil
        }
        let properties = [kCGImageDestinationLossyCompressionQuality as String: min(max(quality, 0), 1)]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return RemoteJPEGFrame(jpeg: output as Data, pixelWidth: image.width, pixelHeight: image.height)
    }
}
