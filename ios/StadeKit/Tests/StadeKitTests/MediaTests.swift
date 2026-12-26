import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import StadeKit

enum Picture {
    static func make(width: Int, height: Int, color: CGColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: height / 2, width: width / 2, height: height - height / 2))
        return context.makeImage()!
    }

    static func encoded(_ image: CGImage, as type: UTType, located: Bool = false) -> Data {
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)!
        let place = [kCGImagePropertyGPSLatitude: 41.0, kCGImagePropertyGPSLatitudeRef: "N"] as CFDictionary
        CGImageDestinationAddImage(destination, image, located ? [kCGImagePropertyGPSDictionary: place] as CFDictionary : nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    static func animation(frames: Int, width: Int, height: Int) -> Data {
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.gif.identifier as CFString, frames, nil)!
        for index in 0..<frames {
            let color = CGColor(srgbRed: Double(index) / Double(frames), green: 0.5, blue: 0, alpha: 1)
            CGImageDestinationAddImage(
                destination, make(width: width, height: height, color: color),
                [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary
            )
        }
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    static func properties(_ contents: Data) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(contents as CFData, nil)!, 0, nil) as! [CFString: Any]
    }

    static func size(_ contents: Data) -> [Int] {
        let known = properties(contents)
        return [known[kCGImagePropertyPixelWidth] as! Int, known[kCGImagePropertyPixelHeight] as! Int]
    }

    static func pixel(_ contents: Data, _ x: Int, _ y: Int) -> [UInt8] {
        let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(contents as CFData, nil)!, 0, nil)!
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return bytes
    }
}

enum Film {
    static func make(codec: AVVideoCodecType, type: AVFileType, seconds: Int, size: Int = 320, noisy: Bool = false) async throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("stade-test-" + UUID().uuidString)
            .appendingPathExtension(type == .mov ? "mov" : "mp4")
        let writer = try AVAssetWriter(outputURL: file, fileType: type)
        let place = AVMutableMetadataItem()
        place.identifier = .quickTimeMetadataLocationISO6709
        place.dataType = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
        place.value = "+41.0000+029.0000/" as NSString
        writer.metadata = [place]
        var settings: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: size, AVVideoHeightKey: size]
        if noisy { settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: 12_000_000] }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size, kCVPixelBufferHeightKey as String: size
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        var generator = SystemRandomNumberGenerator()
        for frame in 0..<(seconds * 15) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            let length = CVPixelBufferGetBytesPerRow(buffer!) * size
            let words = CVPixelBufferGetBaseAddress(buffer!)!.bindMemory(to: UInt64.self, capacity: length / 8)
            for index in 0..<(length / 8) { words[index] = noisy ? generator.next() : UInt64(frame * 7 % 255) &* 0x0101010101010101 }
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            adaptor.append(buffer!, withPresentationTime: CMTime(value: Int64(frame), timescale: 15))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return file
    }
}

@Suite("Media")
struct MediaTests {
    @Test func editsDrawAndCropLikeKotlin() throws {
        let source = Picture.encoded(Picture.make(width: 800, height: 400), as: .png)
        let line = PictureStroke(points: [CGPoint(x: 0.1, y: 0.9), CGPoint(x: 0.9, y: 0.9)], color: 0x4caf50)
        let drawn = try PictureEditing.apply(crop: nil, strokes: [line], to: source)
        #expect(StickerFormat.isJPEG(drawn))
        #expect(Picture.size(drawn) == [800, 400])
        let green = Picture.pixel(drawn, 400, 360)
        #expect(green[1] > green[0] && green[1] > green[2])
        let red = Picture.pixel(drawn, 600, 80)
        #expect(red[0] > 200 && red[2] < 60)
        let cropped = try PictureEditing.apply(crop: CropArea(left: 0, top: 0, right: 0.25, bottom: 0.5), strokes: [], to: source)
        #expect(Picture.size(cropped) == [200, 200])
        #expect(Picture.pixel(cropped, 100, 100)[2] > 200)
        #expect(throws: MessageImage.Failure.unreadable) { try PictureEditing.apply(crop: nil, strokes: [], to: Data([1, 2])) }
    }

    @Test func cropsKeepTheirLimits() {
        let square = CropArea.full.square(width: 200, height: 100)
        #expect(square == CropArea(left: 0.25, top: 0, right: 0.75, bottom: 1))
        let small = CropArea.full.resized(.topLeft, x: 5, y: 5)
        #expect(abs(small.left - 0.9) < 1e-9 && abs(small.top - 0.9) < 1e-9)
        let moved = CropArea(left: 0.2, top: 0.2, right: 0.6, bottom: 0.6).moved(x: 3, y: -3)
        #expect(abs(moved.left - 0.6) < 1e-9 && moved.top == 0 && abs(moved.bottom - 0.4) < 1e-9)
        #expect(CropArea.full.isFull && !small.isFull)
    }

    @Test func rotationTurnsClockwiseAndAvatarsAreSmall() throws {
        let source = Picture.encoded(Picture.make(width: 200, height: 100), as: .jpeg, located: true)
        #expect(Picture.properties(source)[kCGImagePropertyGPSDictionary] != nil)
        let turned = try PictureEditing.rotated(source)
        #expect(Picture.size(turned) == [100, 200])
        #expect(Picture.pixel(turned, 75, 20)[2] > 200)
        #expect(Picture.properties(turned)[kCGImagePropertyGPSDictionary] == nil)
        let avatar = try PictureEditing.avatar(from: Picture.encoded(Picture.make(width: 900, height: 900), as: .jpeg, located: true))
        #expect(Picture.size(avatar) == [512, 512])
        #expect(Picture.properties(avatar)[kCGImagePropertyGPSDictionary] == nil)
    }

    @Test func stickersAreNormalizedAndAnimationsKept() throws {
        let still = try #require(StickerPicture.normalized(Picture.encoded(Picture.make(width: 1024, height: 512), as: .jpeg, located: true)))
        #expect(StickerFormat.isPNG(still))
        #expect(Picture.size(still) == [512, 256])
        #expect(Picture.properties(still)[kCGImagePropertyGPSDictionary] == nil)
        let gif = Picture.animation(frames: 5, width: 40, height: 40)
        #expect(StickerPicture.normalized(gif) == gif)
        let animation = try #require(AnimatedPicture(gif))
        #expect(animation.delays.count == 5)
        #expect(abs(animation.duration - 1) < 0.001)
        let first = try #require(animation.frame(0)), last = try #require(animation.frame(4))
        #expect(first.width == 40 && last.width == 40 && animation.frame(5) == nil)
        #expect(StickerPicture.normalized(Data([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10, 1])) == nil)
        #expect(StickerPicture.normalized(gif + Data(count: Attachment.maximumBytes)) == nil)
        #expect(AnimatedPicture(gif.prefix(30)) == nil)
    }

    @Test func animationsStayWithinTheFrameBudget() throws {
        let long = try #require(AnimatedPicture(Picture.animation(frames: 200, width: 20, height: 20)))
        #expect(long.delays.count == 160)
        let large = try #require(AnimatedPicture(Picture.animation(frames: 40, width: 1200, height: 1000)))
        #expect(large.delays.count == 20)
        #expect(AnimatedPicture(Picture.animation(frames: 3, width: 1300, height: 1300)) == nil)
    }

    @Test func compatibleVideoIsCopiedWithoutItsLocation() async throws {
        let source = try await Film.make(codec: .h264, type: .mp4, seconds: 2)
        defer { try? FileManager.default.removeItem(at: source) }
        let video = try await MessageVideo(preparing: source)
        try await check(video, size: 320)
    }

    @Test func otherVideoBecomesPlayableEverywhere() async throws {
        let source = try await Film.make(codec: .hevc, type: .mov, seconds: 2)
        defer { try? FileManager.default.removeItem(at: source) }
        #expect(try Data(contentsOf: source).range(of: Data("+41.0000".utf8)) != nil)
        let video = try await MessageVideo(preparing: source)
        try await check(video, size: nil)
    }

    @Test func videoOverTheLimitIsRefusedAndLeavesNothingBehind() async throws {
        let source = try await Film.make(codec: .h264, type: .mp4, seconds: 40, size: 640, noisy: true)
        defer { try? FileManager.default.removeItem(at: source) }
        #expect(try Data(contentsOf: source).count > Attachment.maximumBytes)
        await #expect(throws: MessageVideo.Failure.tooLarge) { try await MessageVideo(preparing: source) }
        let text = FileManager.default.temporaryDirectory.appendingPathComponent("stade-test-text.mp4")
        try Data("not a film".utf8).write(to: text)
        defer { try? FileManager.default.removeItem(at: text) }
        await #expect(throws: MessageVideo.Failure.unreadable) { try await MessageVideo(preparing: text) }
    }

    private func check(_ video: MessageVideo, size: Int?) async throws {
        #expect(video.data.count <= Attachment.maximumBytes)
        #expect(video.data.slice(4, 4) == Data("ftyp".utf8))
        #expect(video.data.range(of: Data("+41.0000".utf8)) == nil)
        let memory = InMemoryVideo(video.data)
        let track = try #require(try await memory.asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.formatDescriptions).allSatisfy { $0.mediaSubType == .h264 })
        #expect(abs(try await memory.asset.load(.duration).seconds - 2) < 0.2)
        if let size { #expect(try await track.load(.naturalSize).width == CGFloat(size)) }
        #expect(await memory.poster(maximumEdge: 100) != nil)
    }
}
