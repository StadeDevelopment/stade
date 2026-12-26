import StadeKit
import StadeUI
import SwiftUI

struct VoiceMessageContent: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @State private var note: VoiceNote?
    @State private var isLoaded = false
    @State private var problem: ChatTextKey?
    let message: ChatMessage
    let player: VoicePlayer

    var body: some View {
        HStack(spacing: 4) {
            Button {
                guard let note else { return }
                Task {
                    problem = nil
                    do {
                        try await player.toggle(note, id: message.id)
                    } catch {
                        problem = error as? VoiceFailure == .unavailable ? .voiceCodecUnavailable : .voicePlaybackFailed
                    }
                }
            } label: {
                Image(systemName: player.isPlaying(message.id) ? "pause.fill" : "play.fill")
                    .font(.system(size: 20))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(StadePressStyle())
            .disabled(note == nil)
            VStack(alignment: .leading, spacing: 4) {
                GeometryReader { space in
                    Capsule().fill(.foreground.opacity(0.25))
                    Capsule().fill(.foreground).frame(width: space.size.width * (player.playing == message.id ? player.progress : 0))
                }
                .frame(height: 3)
                Text(note.map { ChatText.duration(max(0, $0.duration)) } ?? (isLoaded ? "" : " "))
                    .typography(.labelMedium)
                    .opacity(0.7)
                if let problem { Text(strings(problem)).typography(.labelMedium).foregroundStyle(palette.error.color) }
            }
        }
        .frame(width: 236)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(strings(.voiceMessage))
        .accessibilityIdentifier("voiceMessage")
        .task(id: message.id) {
            let content = message.content
            note = await Task.detached { content.voice }.value
            isLoaded = true
        }
    }
}

struct PendingVoiceRow: View {
    static let playerID = "pending"

    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    let note: VoiceNote
    let player: VoicePlayer
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ChatIconButton(
                symbol: player.isPlaying(Self.playerID) ? "pause.fill" : "play.fill", title: strings(.voiceMessage)
            ) { Task { try? await player.toggle(note, id: Self.playerID) } }
                .foregroundStyle(palette.primary.color)
            Text(ChatText.duration(note.duration)).typography(.bodyMedium).frame(maxWidth: .infinity, alignment: .leading)
            ChatIconButton(symbol: "xmark", title: strings(.removeAttachment)) {
                player.stop()
                onRemove()
            }
        }
        .foregroundStyle(palette.onSurfaceVariant.color)
        .padding(.horizontal, 8)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 24))
        .accessibilityIdentifier("pendingVoice")
    }
}

struct RecordingStrip: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var isDimmed = false
    let elapsed: Int
    let cancelProgress: Double
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onCancel) {
                Image(systemName: "trash.fill")
                    .font(.system(size: 17))
                    .scaleEffect(1 + cancelProgress * 0.6)
                    .foregroundStyle(cancelProgress > 0.5 ? palette.error.color : palette.onSurfaceVariant.color)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(StadePressStyle())
            .accessibilityLabel(strings(.voiceCancelRecording))
            .accessibilityIdentifier("cancelRecording")
            Circle().fill(palette.error.color).frame(width: 9, height: 9).opacity(isDimmed ? 0.25 : 1)
            Text(ChatText.duration(elapsed)).typography(.bodyMedium).monospacedDigit().foregroundStyle(palette.onBackground.color)
            Spacer(minLength: 0)
            Text(strings(.voiceSlideToCancel))
                .typography(.labelMedium)
                .lineLimit(1)
                .foregroundStyle(palette.onSurfaceVariant.color.opacity(1 - cancelProgress))
                .accessibilityHidden(true)
        }
        .padding(.leading, 6)
        .padding(.trailing, 14)
        .frame(height: 54)
        .background(palette.surfaceContainerHigh.color, in: Capsule())
        .onAppear {
            guard !reducesMotion else { return }
            withAnimation(.linear(duration: 0.65).repeatForever(autoreverses: true)) { isDimmed = true }
        }
    }
}

struct VoiceSendButton: View {
    enum Mode: Equatable {
        case microphone
        case stop
        case send
    }

    private static let cancelDistance = 96.0

    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @Environment(\.layoutDirection) private var direction
    @State private var drag = 0.0
    @State private var cancels = 0
    let mode: Mode
    @Binding var cancelProgress: Double
    let onTap: () -> Void
    let onSchedule: () -> Void
    let onCancel: () -> Void

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 22, weight: .medium))
            .foregroundStyle(tint)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 54, height: 54)
            .background(mode == .send ? palette.primary.color : palette.surfaceContainerHigh.color, in: Circle())
            .contentShape(Circle())
            .offset(x: drag)
            .onTapGesture(perform: onTap)
            .onLongPressGesture {
                guard mode == .send else { return }
                cancels += 1
                onSchedule()
            }
            .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged(move).onEnded { _ in reset() })
            .sensoryFeedback(.impact, trigger: cancels)
            .onChange(of: mode) { reset() }
            .animation(.easeOut(duration: 0.22), value: mode)
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(title)
            .accessibilityAction(.default, onTap)
            .accessibilityActions { if mode == .send { Button(strings(.scheduleConfirmAction), action: onSchedule) } }
            .accessibilityIdentifier("sendMessage")
    }

    private func move(_ value: DragGesture.Value) {
        guard mode == .stop else { return }
        let sign = direction == .rightToLeft ? -1.0 : 1.0
        let distance = min(0, value.translation.width * sign)
        drag = max(distance, -Self.cancelDistance * 1.2) * sign
        cancelProgress = min(1, -distance / Self.cancelDistance)
        guard cancelProgress >= 1 else { return }
        cancels += 1
        reset()
        onCancel()
    }

    private func reset() {
        drag = 0
        cancelProgress = 0
    }

    private var symbol: String {
        switch mode {
        case .microphone: "mic.fill"
        case .stop: "stop.fill"
        case .send: "paperplane.fill"
        }
    }

    private var title: String {
        switch mode {
        case .microphone: strings(.recordVoice)
        case .stop: strings(.stopRecording)
        case .send: strings(.sendButton)
        }
    }

    private var tint: Color {
        switch mode {
        case .microphone: palette.primary.color
        case .stop: palette.error.color
        case .send: palette.onPrimary.color
        }
    }
}
