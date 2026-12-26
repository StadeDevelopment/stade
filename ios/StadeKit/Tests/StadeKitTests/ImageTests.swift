import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import StadeKit

enum SyntheticPicture {
    static func image(width: Int, height: Int, noise: Bool = false, opaque: Bool = true) -> CGImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var generator = SystemRandomNumberGenerator()
        for index in 0..<(width * height) {
            let isLeft = index % width < width / 2
            if noise {
                let value = generator.next()
                for channel in 0..<3 { pixels[index * 4 + channel] = UInt8(truncatingIfNeeded: value >> (8 * UInt64(channel))) }
            } else {
                pixels[index * 4] = isLeft ? 255 : 0
                pixels[index * 4 + 2] = isLeft ? 0 : 255
            }
            pixels[index * 4 + 3] = 255
            if !opaque { for channel in 0..<4 { pixels[index * 4 + channel] = 0 } }
        }
        return pixels.withUnsafeMutableBytes {
            CGContext(
                data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!.makeImage()!
        }
    }

    static func encoded(_ image: CGImage, as type: UTType, properties: [CFString: Any] = [:]) -> Data {
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        return output as Data
    }

    static func properties(of data: Data) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil) as? [CFString: Any] ?? [:]
    }

    static func color(of data: Data, x: Double, y: Double) -> [UInt8] {
        let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil)!
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes {
            let context = CGContext(
                data: $0.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.draw(image, in: CGRect(
                x: -x * Double(image.width), y: -y * Double(image.height), width: Double(image.width), height: Double(image.height)
            ))
        }
        return pixel
    }
}

@Suite("Pictures")
struct ImageTests {
    @Test func aPhotoLosesItsPlaceAndItsCameraButKeepsItsDirection() throws {
        let photo = SyntheticPicture.encoded(SyntheticPicture.image(width: 1600, height: 800), as: .jpeg, properties: [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Synthetic Camera"]
        ])
        #expect(SyntheticPicture.properties(of: photo)[kCGImagePropertyGPSDictionary] != nil)
        let prepared = try MessageImage(preparing: photo).data
        let properties = SyntheticPicture.properties(of: prepared)
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        #expect(prepared.range(of: Data("Synthetic Camera".utf8)) == nil)
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 640)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 1280)
        #expect((properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        let top = SyntheticPicture.color(of: prepared, x: 0.5, y: 0.9), bottom = SyntheticPicture.color(of: prepared, x: 0.5, y: 0.1)
        #expect(top[0] > 200 && top[2] < 60, "\(top)")
        #expect(bottom[2] > 200 && bottom[0] < 60, "\(bottom)")
    }

    @Test func smallTransparentPicturesBecomeWhiteAndKeepTheirSize() throws {
        let source = SyntheticPicture.encoded(SyntheticPicture.image(width: 40, height: 20, opaque: false), as: .png)
        let prepared = try MessageImage(preparing: source).data
        #expect(SyntheticPicture.properties(of: prepared)[kCGImagePropertyPixelWidth] as? Int == 40)
        #expect(SyntheticPicture.color(of: prepared, x: 0.5, y: 0.5).allSatisfy { $0 > 250 })
    }

    @Test func aBusyPictureStillFits() throws {
        let source = SyntheticPicture.encoded(SyntheticPicture.image(width: 1280, height: 1280, noise: true), as: .png)
        #expect(try MessageImage(preparing: source).data.count <= MessageImage.maximumBytes)
    }

    @Test(arguments: [Data(), Data("hello".utf8), Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8), Data([0xff, 0xd8, 0xff])])
    func otherFilesAreRefused(_ contents: Data) {
        #expect(throws: MessageImage.Failure.unreadable) { try MessageImage(preparing: contents) }
        #expect(MessageImage.decoded(contents, maximumEdge: 100) == nil)
    }

    @Test func aPictureReachesTheOtherSideWithItsCaption() async throws {
        let left = try await TestDevice("Ayşe"), right = try await TestDevice("Bora")
        defer { left.remove(); right.remove() }
        let peer = try await left.session.accept(right.session.invitation(), alias: "").contactID
        let owner = try await right.session.accept(left.session.invitation(), alias: "").contactID
        let image = try MessageImage(preparing: SyntheticPicture.encoded(SyntheticPicture.image(width: 1280, height: 1280, noise: true), as: .png))
        try await left.session.send(image, caption: "  two\nlines 🎈 ", to: peer)
        let first = try await left.session.messages(with: peer)[0]
        #expect(first.content.kind == .image)
        try await left.session.send(image, to: peer, replyingTo: first.id)
        let (near, far) = LoopbackConnection.pair()
        async let one: Void = left.session.serve(near, outbound: true)
        async let two: Void = right.session.serve(far, outbound: false)
        #expect(try await eventually { try await right.session.messages(with: owner).count == 2 })
        let received = try await right.session.messages(with: owner)
        #expect(received.map(\.content.kind) == [.image, .image])
        #expect(received.map(\.content.caption) == ["two\nlines 🎈", ""])
        #expect(received.allSatisfy { $0.content.imageData == image.data })
        #expect(received[1].content.replyTo == first.id)
        #expect(try await eventually { try await left.session.messages(with: peer).allSatisfy { $0.state == .delivered } })
        await left.session.disconnect()
        await right.session.disconnect()
        _ = try? await (one, two)
    }

    @Test func aSmallFileThatUnpacksToAHugePictureIsNotOpened() throws {
        let bomb = SyntheticPicture.encoded(SyntheticPicture.image(width: 5000, height: 3300), as: .png)
        #expect(bomb.count < 1_000_000)
        #expect(MessageImage.decoded(bomb, maximumEdge: 900) == nil)
        let normal = SyntheticPicture.encoded(SyntheticPicture.image(width: 1280, height: 960), as: .jpeg)
        #expect(MessageImage.decoded(normal, maximumEdge: 900)?.width == 900)
    }

    @Test func damagedPictureTextIsNotAPicture() {
        #expect(MessageBody("STADE_IMG_V1:%%%").imageData == nil)
        #expect(MessageBody("STADE_IMG_V1:").imageData.flatMap { MessageImage.decoded($0, maximumEdge: 10) } == nil)
        #expect(MessageBody("plain").imageData == nil)
        #expect(MessageBody("STADE_VID_V1:AAAA").imageData == nil)
    }

    @Test func aStickerIsAPicture() throws {
        let sticker = SyntheticPicture.encoded(SyntheticPicture.image(width: 64, height: 64, opaque: false), as: .png)
        let body = MessageBody("STADE_STK_V1:" + sticker.base64EncodedString())
        #expect(body.kind == .sticker && body.isPicture && body.imageData == sticker)
        #expect(MessageImage.decoded(sticker, maximumEdge: 900)?.width == 64)
    }
}
