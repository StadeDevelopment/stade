import CoreTransferable
import PhotosUI
import StadeKit
import StadeUI
import SwiftUI
import UniformTypeIdentifiers

struct PickedMedia: Sendable {
    var pictures = [MessageImage]()
    var video: MessageVideo?
    var problems = [ChatKey]()
}

struct PickedFilm: Transferable {
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("stade-picked-" + UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: copy.path)
            return PickedFilm(file: copy)
        }
    }
}

enum MediaPicking {
    static func load(_ items: [PhotosPickerItem]) async -> PickedMedia {
        var picked = PickedMedia()
        for item in items {
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) || $0.conforms(to: .video) }) {
                guard picked.video == nil else { continue }
                await film(item, into: &picked)
            } else {
                await picture(item, into: &picked)
            }
        }
        return picked
    }

    private static func film(_ item: PhotosPickerItem, into picked: inout PickedMedia) async {
        guard let film = try? await item.loadTransferable(type: PickedFilm.self) else {
            picked.problems.append(.videoSendFailed)
            return
        }
        defer { try? FileManager.default.removeItem(at: film.file) }
        do {
            picked.video = try await MessageVideo(preparing: film.file)
        } catch {
            picked.problems.append(error as? MessageVideo.Failure == .tooLarge ? .videoTooBig : .videoSendFailed)
        }
    }

    private static func picture(_ item: PhotosPickerItem, into picked: inout PickedMedia) async {
        guard let contents = try? await item.loadTransferable(type: Data.self) else {
            picked.problems.append(.photoSendFailed)
            return
        }
        do {
            picked.pictures.append(try await Task.detached { try MessageImage(preparing: contents) }.value)
        } catch {
            picked.problems.append(error as? MessageImage.Failure == .tooLarge ? .photoTooBig : .photoSendFailed)
        }
    }
}

struct PendingPicturesStrip: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    let pictures: [MessageImage]
    let onEdit: (Int) -> Void
    let onRemove: (Int) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(pictures.enumerated()), id: \.offset) { index, picture in
                    ZStack(alignment: .topTrailing) {
                        Button { onEdit(index) } label: {
                            Group {
                                if let shown = UIImage(data: picture.data) {
                                    Image(uiImage: shown).resizable().scaledToFill()
                                } else {
                                    Image(systemName: "photo.badge.exclamationmark")
                                }
                            }
                            .frame(width: 72, height: 72)
                            .background(palette.surfaceContainerHigh.color)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(strings(.cropToolAction))
                        Button { onRemove(index) } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.onErrorContainer.color)
                                .frame(width: 20, height: 20)
                                .background(palette.errorContainer.color, in: Circle())
                                .frame(width: 44, height: 44, alignment: .topTrailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(strings(.removeAttachment))
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("pendingPictures")
    }
}
