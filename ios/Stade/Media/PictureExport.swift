import Photos
import StadeKit
import UIKit
import UniformTypeIdentifiers

enum PictureExport {
    static func save(_ contents: Data) async -> ChatTextKey {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { return .imageSaveFailed }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: contents, options: nil)
            }
            return .imageSaved
        } catch {
            return .imageSaveFailed
        }
    }

    @MainActor static func copy(_ contents: Data) -> ChatTextKey {
        guard let source = CGImageSourceCreateWithData(contents as CFData, nil), let type = CGImageSourceGetType(source) as String? else {
            return .imageCopyFailed
        }
        UIPasteboard.general.setItems([[type: contents]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        return .imageCopied
    }
}
