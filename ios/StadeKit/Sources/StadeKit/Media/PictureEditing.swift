import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct CropArea: Equatable, Sendable {
    public static let minimumSide = 0.1
    public static let full = CropArea(left: 0, top: 0, right: 1, bottom: 1)

    public var left: Double
    public var top: Double
    public var right: Double
    public var bottom: Double

    public init(left: Double, top: Double, right: Double, bottom: Double) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    public var isFull: Bool { left <= 0.001 && top <= 0.001 && right >= 0.999 && bottom >= 0.999 }

    public func square(width: Int, height: Int) -> CropArea {
        guard width > 0, height > 0 else { return self }
        let side = min((right - left) * Double(width), (bottom - top) * Double(height))
        let across = min(max(side / Double(width), 0), 1), down = min(max(side / Double(height), 0), 1)
        let newLeft = min(max((left + right) / 2 - across / 2, 0), 1 - across)
        let newTop = min(max((top + bottom) / 2 - down / 2, 0), 1 - down)
        return CropArea(left: newLeft, top: newTop, right: newLeft + across, bottom: newTop + down)
    }

    public func moved(x: Double, y: Double) -> CropArea {
        let width = right - left, height = bottom - top
        let newLeft = min(max(left + x, 0), 1 - width), newTop = min(max(top + y, 0), 1 - height)
        return CropArea(left: newLeft, top: newTop, right: newLeft + width, bottom: newTop + height)
    }

    public enum Corner: CaseIterable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    public func resized(_ corner: Corner, x: Double, y: Double) -> CropArea {
        var area = self
        switch corner {
        case .topLeft, .bottomLeft: area.left = min(max(left + x, 0), right - Self.minimumSide)
        case .topRight, .bottomRight: area.right = min(max(right + x, left + Self.minimumSide), 1)
        }
        switch corner {
        case .topLeft, .topRight: area.top = min(max(top + y, 0), bottom - Self.minimumSide)
        case .bottomLeft, .bottomRight: area.bottom = min(max(bottom + y, top + Self.minimumSide), 1)
        }
        return area
    }
}

public struct PictureStroke: Equatable, Sendable {
    public static let width = 0.012

    public var points: [CGPoint]
    public let color: UInt32

    public init(points: [CGPoint], color: UInt32) {
        self.points = points
        self.color = color
    }
}

public enum PictureEditing {
    public static let avatarEdge = 512
    static let editingEdge = 4096
    private static let ownPixels = 100_000_000

    public static func apply(crop: CropArea?, strokes: [PictureStroke], to contents: Data) throws -> Data {
        guard let source = MessageImage.decoded(contents, maximumEdge: editingEdge, maximumPixels: ownPixels) else {
            throw MessageImage.Failure.unreadable
        }
        let width = Double(source.width), height = Double(source.height)
        let drawn = try draw(width: source.width, height: source.height, opaque: true) { context in
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: 0, y: height)
            context.scaleBy(x: 1, y: -1)
            for stroke in strokes { draw(stroke, width: width, height: height, in: context) }
        }
        guard let crop, !crop.isFull else { return try encode(drawn, as: .jpeg, quality: 0.9) }
        func pixel(_ value: Double, _ range: ClosedRange<Int>) -> Int { min(max(Int(value.rounded()), range.lowerBound), range.upperBound) }
        let left = pixel(crop.left * width, 0...source.width - 1), top = pixel(crop.top * height, 0...source.height - 1)
        let right = pixel(crop.right * width, left + 1...source.width), bottom = pixel(crop.bottom * height, top + 1...source.height)
        guard let cropped = drawn.cropping(to: CGRect(x: left, y: top, width: right - left, height: bottom - top)) else {
            throw MessageImage.Failure.unreadable
        }
        return try encode(cropped, as: .jpeg, quality: 0.9)
    }

    public static func reduced(_ contents: Data) throws -> Data {
        guard let source = MessageImage.decoded(contents, maximumEdge: MessageImage.maximumEdge, maximumPixels: ownPixels) else {
            throw MessageImage.Failure.unreadable
        }
        return try encode(redrawn(source, opaque: false), as: .png)
    }

    public static func rotated(_ contents: Data) throws -> Data {
        guard let source = MessageImage.decoded(contents, maximumEdge: editingEdge, maximumPixels: ownPixels) else {
            throw MessageImage.Failure.unreadable
        }
        let turned = try draw(width: source.height, height: source.width, opaque: false) { context in
            context.translateBy(x: 0, y: Double(source.width))
            context.rotate(by: -.pi / 2)
            context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        }
        return try encode(turned, as: .png)
    }

    public static func avatar(from contents: Data) throws -> Data {
        guard let source = MessageImage.decoded(contents, maximumEdge: avatarEdge, maximumPixels: ownPixels) else {
            throw MessageImage.Failure.unreadable
        }
        return try encode(redrawn(source, opaque: true), as: .jpeg, quality: 0.85)
    }

    static func redrawn(_ source: CGImage, opaque: Bool) throws -> CGImage {
        try draw(width: source.width, height: source.height, opaque: opaque) {
            $0.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        }
    }

    static func encode(_ image: CGImage, as type: UTType, quality: Double = 1) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
            throw MessageImage.Failure.unreadable
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MessageImage.Failure.unreadable }
        return output as Data
    }

    private static func draw(_ stroke: PictureStroke, width: Double, height: Double, in context: CGContext) {
        guard let first = stroke.points.first else { return }
        let line = PictureStroke.width * width
        func place(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * width, y: point.y * height) }
        let color = CGColor(
            srgbRed: Double(stroke.color >> 16 & 0xff) / 255, green: Double(stroke.color >> 8 & 0xff) / 255,
            blue: Double(stroke.color & 0xff) / 255, alpha: 1
        )
        if stroke.points.count == 1 {
            let center = place(first)
            context.setFillColor(color)
            context.fillEllipse(in: CGRect(x: center.x - line / 2, y: center.y - line / 2, width: line, height: line))
        } else {
            context.setStrokeColor(color)
            context.setLineWidth(line)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addLines(between: stroke.points.map(place))
            context.strokePath()
        }
    }

    private static func draw(width: Int, height: Int, opaque: Bool, _ body: (CGContext) -> Void) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue
              )
        else { throw MessageImage.Failure.unreadable }
        if opaque {
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        body(context)
        guard let image = context.makeImage() else { throw MessageImage.Failure.unreadable }
        return image
    }
}
