import StadeKit
import StadeUI
import SwiftUI

struct AnimatedPictureView: View {
    private struct Request: Equatable {
        let contents: Data
        let edge: Int
        let moves: Bool
    }

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var shown: CGImage?
    @State private var isLoaded = false
    let contents: Data
    var size: CGFloat = 120
    var moves = true

    var body: some View {
        Group {
            if let shown {
                Image(decorative: shown, scale: 1).resizable().scaledToFit()
            } else if isLoaded {
                Image(systemName: "photo.badge.exclamationmark").icon(28)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Request(contents: contents, edge: edge, moves: moves && !reducesMotion)) { await play() }
        .onDisappear { shown = nil }
    }

    private var edge: Int { min(StickerPicture.maximumEdge, Int((size * displayScale).rounded(.up))) }

    private func play() async {
        let contents = contents, edge = edge
        let animation = moves && !reducesMotion ? await Task.detached { AnimatedPicture(contents, maximumEdge: edge) }.value : nil
        guard let animation else {
            shown = await Task.detached { MessageImage.decoded(contents, maximumEdge: edge) }.value
            isLoaded = true
            return
        }
        var index = 0
        while !Task.isCancelled {
            let current = index, due = ContinuousClock.now + .seconds(animation.delays[index])
            guard let frame = await Task.detached(operation: { animation.frame(current) }).value, !Task.isCancelled else { return }
            shown = frame
            isLoaded = true
            index = (index + 1) % animation.delays.count
            try? await Task.sleep(until: due)
        }
    }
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
