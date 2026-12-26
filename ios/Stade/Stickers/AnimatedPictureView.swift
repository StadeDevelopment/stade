import StadeKit
import StadeUI
import SwiftUI

struct AnimatedPictureView: View {
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var animation: AnimatedPicture?
    @State private var still: CGImage?
    @State private var isLoaded = false
    @State private var began = Date.now
    let contents: Data

    var body: some View {
        Group {
            if let animation {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: reducesMotion)) { context in
                    picture(animation.image(at: max(0, context.date.timeIntervalSince(began))))
                }
            } else if let still {
                picture(still)
            } else if isLoaded {
                Image(systemName: "photo.badge.exclamationmark").font(.system(size: 24))
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: contents) {
            let contents = contents
            let loaded = await Task.detached { () -> (AnimatedPicture?, CGImage?) in
                if let animation = AnimatedPicture(contents), animation.frames.count > 1 { return (animation, nil) }
                return (nil, MessageImage.decoded(contents, maximumEdge: StickerPicture.maximumEdge))
            }.value
            (animation, still) = loaded
            began = .now
            isLoaded = true
        }
    }

    private func picture(_ image: CGImage) -> some View { Image(decorative: image, scale: 1).resizable().scaledToFit() }
}

struct StickerMessageContent: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @State private var contents: Data?
    @State private var isLoaded = false
    let message: ChatMessage

    var body: some View {
        Group {
            if let contents {
                AnimatedPictureView(contents: contents)
            } else if isLoaded {
                Image(systemName: "photo.badge.exclamationmark").font(.system(size: 24))
            } else {
                Color.clear
            }
        }
        .foregroundStyle(palette.onSurfaceVariant.color)
        .frame(width: 120, height: 120)
        .overlay(alignment: .bottomTrailing) {
            if message.vanishes {
                Image(systemName: "clock")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.onSurfaceVariant.color)
                    .frame(width: 20, height: 20)
                    .background(palette.surfaceContainerHighest.color, in: Circle())
            }
        }
        .accessibilityElement()
        .accessibilityLabel(strings(.stickerMessage))
        .accessibilityIdentifier("stickerMessage")
        .task(id: message.id) {
            let content = message.content
            contents = await Task.detached { content.attachment }.value
            isLoaded = true
        }
    }
}
