import AVKit
import StadeKit
import StadeUI
import SwiftUI

struct VideoMessageContent: View {
    @Environment(\.chatStrings) private var strings
    @State private var contents: Data?
    @State private var isLoaded = false
    @State private var isExpanded = false
    let message: ChatMessage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isExpanded, let contents {
                VideoPlayback(contents: contents)
                    .frame(width: 240, height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Button { isExpanded = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill")
                            .frame(width: 44, height: 44)
                            .background(.foreground.opacity(0.14), in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(strings(.videoMessage)).typography(.bodyMedium)
                            Text(isLoaded && contents == nil ? "" : strings(.tapToPlayVideo)).typography(.labelMedium).opacity(0.7)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(StadePressStyle())
                .disabled(contents == nil)
                .accessibilityIdentifier("videoMessage")
            }
            if !message.content.caption.isEmpty { Text(message.content.caption).typography(.bodyMedium) }
        }
        .task(id: message.id) {
            let content = message.content
            contents = await Task.detached { content.attachment.flatMap { $0.isEmpty ? nil : $0 } }.value
            isLoaded = true
        }
    }
}

struct VideoPlayback: View {
    @State private var source: InMemoryVideo?
    @State private var player = AVPlayer()
    let contents: Data

    var body: some View {
        VideoPlayer(player: player)
            .onAppear {
                guard source == nil else { return }
                let video = InMemoryVideo(contents)
                source = video
                player.allowsExternalPlayback = false
                player.replaceCurrentItem(with: AVPlayerItem(asset: video.asset))
                try? AVAudioSession.sharedInstance().setCategory(.playback)
                player.play()
            }
            .onDisappear {
                player.pause()
                player.replaceCurrentItem(with: nil)
                source = nil
            }
    }
}

struct PendingVideoRow: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "video.fill").foregroundStyle(palette.primary.color)
            Text(strings(.videoAttached)).typography(.bodyMedium).frame(maxWidth: .infinity, alignment: .leading)
            ChatIconButton(symbol: "xmark", title: strings(.removeAttachment), action: onRemove)
        }
        .foregroundStyle(palette.onSurfaceVariant.color)
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 24))
        .accessibilityIdentifier("pendingVideo")
    }
}
