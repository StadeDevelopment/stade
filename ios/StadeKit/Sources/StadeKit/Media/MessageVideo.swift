import AVFoundation
import Foundation
import UniformTypeIdentifiers

public struct MessageVideo: Equatable, Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case unreadable
        case tooLarge
    }

    static let selfContained = [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue]

    public let data: Data

    public init(preparing source: URL) async throws {
        let generation = MediaFiles.generation
        let asset = AVURLAsset(url: source, options: Self.selfContained)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let formats = try? await track.load(.formatDescriptions), !formats.isEmpty
        else { throw Failure.unreadable }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        var audioFormats = [CMFormatDescription]()
        for track in audio { audioFormats += try await track.load(.formatDescriptions) }
        let playsEverywhere = formats.allSatisfy { $0.mediaSubType == .h264 }
            && audioFormats.allSatisfy { CMFormatDescriptionGetMediaSubType($0) == kAudioFormatMPEG4AAC }
        let presets = [AVAssetExportPreset960x540, AVAssetExportPreset640x480]
        for preset in playsEverywhere ? [AVAssetExportPresetPassthrough] + presets : presets {
            guard let made = try await Self.export(asset, preset: preset, from: generation) else { continue }
            data = made
            return
        }
        throw Failure.tooLarge
    }

    func body(caption: String) -> String { Attachment.video(data, caption: caption) }

    private static func export(_ asset: AVAsset, preset: String, from generation: Int) async throws -> Data? {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { return nil }
        let file = try MediaFiles.newFile(extension: "mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        session.outputURL = file
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        session.metadata = []
        session.metadataItemFilter = .forSharing()
        if preset != AVAssetExportPresetPassthrough { session.fileLengthLimit = Int64(Attachment.maximumBytes) }
        let duration = try await asset.load(.duration)
        try await MediaFiles.run(session, from: generation)
        try Task.checkCancellation()
        guard session.status == .completed else { return nil }
        let made = try await AVURLAsset(url: file).load(.duration)
        guard made.seconds >= duration.seconds - 0.5,
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Attachment.maximumBytes
        else { return nil }
        return try Data(contentsOf: file)
    }
}

public final class InMemoryVideo: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    public let asset: AVURLAsset
    private let contents: Data

    public init(_ contents: Data) {
        self.contents = contents
        asset = AVURLAsset(url: URL(string: "stade-memory://video/" + UUID().uuidString + ".mp4")!, options: MessageVideo.selfContained)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: DispatchQueue(label: "stade.video.memory"))
    }

    public func poster(maximumEdge: CGFloat) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maximumEdge, height: maximumEdge)
        return try? await generator.image(at: .zero).image
    }

    public func resourceLoader(
        _ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let information = request.contentInformationRequest {
            information.contentType = UTType.mpeg4Movie.identifier
            information.contentLength = Int64(contents.count)
            information.isByteRangeAccessSupported = true
        }
        if let wanted = request.dataRequest {
            let start = Int(clamping: wanted.requestedOffset)
            guard start <= contents.count else {
                request.finishLoading(with: URLError(.resourceUnavailable))
                return true
            }
            let length = wanted.requestsAllDataToEndOfResource ? contents.count - start : min(wanted.requestedLength, contents.count - start)
            wanted.respond(with: contents.slice(start, length))
        }
        request.finishLoading()
        return true
    }
}
