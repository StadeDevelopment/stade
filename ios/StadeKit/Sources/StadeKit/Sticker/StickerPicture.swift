import CoreGraphics
import Foundation
import ImageIO

public enum StickerPicture {
    public static let maximumEdge = 512

    public static func normalized(_ contents: Data) -> Data? {
        guard !contents.isEmpty, contents.count <= Attachment.maximumBytes, StickerFormat.isSticker(contents) else { return nil }
        if StickerFormat.isAnimated(contents) { return contents }
        guard let source = MessageImage.decoded(contents, maximumEdge: maximumEdge),
              let drawn = try? PictureEditing.redrawn(source, opaque: false), let encoded = try? PictureEditing.encode(drawn, as: .png),
              encoded.count <= Attachment.maximumBytes
        else { return nil }
        return encoded
    }
}

public struct AnimatedPicture: Sendable {
    public struct Frame: Sendable {
        public let image: CGImage
        public let start: Double
    }

    private static let maximumFrames = 160
    private static let maximumFramePixels = 1_600_000
    private static let maximumTotalPixels = 24_000_000
    private static let defaultDelay = 0.1

    public let frames: [Frame]
    public let duration: Double

    public init?(_ contents: Data, maximumEdge: Int = StickerPicture.maximumEdge) {
        guard contents.count <= Attachment.maximumBytes, StickerFormat.isAnimated(contents),
              let source = CGImageSourceCreateWithData(contents as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1, let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = size[kCGImagePropertyPixelWidth] as? Int, let height = size[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= Self.maximumFramePixels / height
        else { return nil }
        let allowed = min(count, Self.maximumFrames, max(1, Self.maximumTotalPixels / (width * height)))
        var frames = [Frame]()
        var time = 0.0
        for index in 0..<allowed {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: min(maximumEdge, max(width, height))
            ] as CFDictionary) else { break }
            frames.append(Frame(image: image, start: time))
            time += Self.delay(of: index, in: source)
        }
        guard frames.count > 1, time > 0 else { return nil }
        self.frames = frames
        duration = time
    }

    public func image(at time: Double) -> CGImage {
        let position = time.truncatingRemainder(dividingBy: duration)
        return (frames.last { $0.start <= position } ?? frames[0]).image
    }

    private static func delay(of index: Int, in source: CGImageSource) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let webp = properties?[kCGImagePropertyWebPDictionary] as? [CFString: Any]
        let value = gif?[kCGImagePropertyGIFUnclampedDelayTime] ?? gif?[kCGImagePropertyGIFDelayTime]
            ?? webp?[kCGImagePropertyWebPUnclampedDelayTime] ?? webp?[kCGImagePropertyWebPDelayTime]
        guard let delay = value as? Double, delay > 0 else { return defaultDelay }
        return delay
    }
}
