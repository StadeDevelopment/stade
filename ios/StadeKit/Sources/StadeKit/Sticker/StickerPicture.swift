import CoreGraphics
import Foundation
import ImageIO

public enum StickerPicture {
    public static let maximumEdge = 512
    private static let ownPixels = 100_000_000

    static func made(from contents: Data) -> Data? {
        StickerFormat.isAnimated(contents) ? normalized(contents) : drawn(contents, maximumPixels: ownPixels)
    }

    static func normalized(_ contents: Data) -> Data? {
        guard !contents.isEmpty, contents.count <= Attachment.maximumBytes, StickerFormat.isSticker(contents) else { return nil }
        guard StickerFormat.isAnimated(contents) else { return drawn(contents, maximumPixels: MessageImage.receivedPixels) }
        return isComplete(contents) ? contents : nil
    }

    private static func drawn(_ contents: Data, maximumPixels: Int) -> Data? {
        guard let source = MessageImage.decoded(contents, maximumEdge: maximumEdge, maximumPixels: maximumPixels),
              let drawn = try? PictureEditing.redrawn(source, opaque: false), let encoded = try? PictureEditing.encode(drawn, as: .png),
              encoded.count <= Attachment.maximumBytes
        else { return nil }
        return encoded
    }

    private static func isComplete(_ contents: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(contents as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete
        else { return false }
        return MessageImage.decoded(contents, maximumEdge: maximumEdge) != nil
    }
}

public final class AnimatedPicture: @unchecked Sendable {
    private static let maximumFrames = 160
    private static let maximumFramePixels = 1_600_000
    private static let maximumTotalPixels = 24_000_000
    private static let defaultDelay = 0.1

    public let delays: [Double]
    public var duration: Double { delays.reduce(0, +) }
    private let source: CGImageSource
    private let edge: Int
    private let lock = NSLock()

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
        self.source = source
        edge = min(maximumEdge, max(width, height))
        delays = (0..<allowed).map { Self.delay(of: $0, in: source) }
        guard delays.count > 1, frame(0) != nil else { return nil }
    }

    public func frame(_ index: Int) -> CGImage? {
        guard delays.indices.contains(index) else { return nil }
        return lock.withLock {
            autoreleasepool {
                CGImageSourceCreateThumbnailAtIndex(source, index, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: edge
                ] as CFDictionary)
            }
        }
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
