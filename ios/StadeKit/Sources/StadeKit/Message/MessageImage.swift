import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct MessageImage: Equatable, Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case unreadable
        case tooLarge
    }

    static let prefix = "STADE_IMG_V1:"
    static let maximumEdge = 1280
    static let maximumBytes = 1400 * 1024
    private static let ownPixels = 100_000_000
    public static let receivedPixels = 16_000_000
    private static let accepted: [UTType] = [.jpeg, .png, .heic, .heif, .webP, .gif, .tiff, .bmp]

    public let data: Data

    public init(preparing contents: Data) throws {
        guard let picture = Self.decoded(contents, maximumEdge: Self.maximumEdge, maximumPixels: Self.ownPixels),
              let opaque = Self.flattened(picture)
        else { throw Failure.unreadable }
        for quality in [0.8, 0.6, 0.4] {
            guard let encoded = Self.jpeg(opaque, quality: quality) else { throw Failure.unreadable }
            if encoded.count <= Self.maximumBytes {
                data = encoded
                return
            }
        }
        throw Failure.tooLarge
    }

    func body(caption: String) -> String {
        Self.prefix + data.base64EncodedString() + (caption.isEmpty ? "" : "\n" + caption)
    }

    public static func decoded(_ contents: Data, maximumEdge: Int, maximumPixels: Int = receivedPixels) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(contents as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), accepted.contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= maximumPixels / height
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maximumEdge, max(width, height))
        ] as CFDictionary)
    }

    private static func flattened(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        return context.makeImage()
    }

    private static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

extension MessageBody {
    public var isPicture: Bool { kind == .image || kind == .sticker }

    public var imageData: Data? {
        guard isPicture else { return nil }
        let encoded = content.utf8.drop { $0 != 0x3a }.dropFirst().prefix { $0 != 0x0a }
        return Data(base64Encoded: Data(encoded))
    }
}
