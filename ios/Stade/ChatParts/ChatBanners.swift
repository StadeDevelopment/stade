import StadeKit
import StadeUI
import SwiftUI

struct PinnedMessageBanner: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    let snippet: String
    let count: Int
    let onOpen: () -> Void
    let onUnpin: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    Capsule().fill(palette.primary.color).frame(width: 3, height: 30)
                    Icon(.pushPin, size: 13).foregroundStyle(palette.primary.color)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(count > 1 ? strings(.pinnedMessagesBanner, count) : strings(.pinnedMessageLabel))
                            .typography(.labelMedium).foregroundStyle(palette.primary.color)
                        Text(snippet).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(StadePressStyle())
            ChatIconButton(icon: .close, title: strings(.unpinMessageAction), size: 14, action: onUnpin)
                .foregroundStyle(palette.onSurfaceVariant.color)
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(palette.surfaceContainerHigh.color)
        .accessibilityIdentifier("pinnedBanner")
    }
}

struct TypingDots: View {
    private static let cycle = 1.1

    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    var size: CGFloat = 7

    var body: some View {
        TimelineView(.animation(paused: reducesMotion)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.cycle) / Self.cycle
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { index in
                    let lift = reducesMotion ? 0.5 : Self.lift(phase, index)
                    Circle().frame(width: size, height: size).opacity(0.45 + 0.55 * lift).offset(y: reducesMotion ? 0 : -5 * lift)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private static func lift(_ phase: Double, _ index: Int) -> Double {
        let shifted = phase - Double(index) * 0.15
        let time = shifted < 0 ? shifted + 1 : shifted
        return time >= 0.45 ? 0 : sin(time / 0.45 * .pi)
    }
}

struct TypingBubble: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings

    var body: some View {
        TypingDots()
            .foregroundStyle(palette.onSurfaceVariant.color)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(palette.surfaceContainerHighest.color, in: UnevenRoundedRectangle(
                topLeadingRadius: 18, bottomLeadingRadius: 4, bottomTrailingRadius: 18, topTrailingRadius: 18
            ))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
            .accessibilityElement()
            .accessibilityLabel(strings(.typingIndicator))
            .accessibilityIdentifier("typing")
    }
}

@MainActor
final class TypingReporter {
    private static let refresh = Duration.seconds(4)
    private static let idle = Duration.seconds(3)

    private let send: (Bool) async -> Void
    private var sentAt: ContinuousClock.Instant?
    private var pause: Task<Void, Never>?

    init(send: @escaping (Bool) async -> Void) { self.send = send }

    func changed(_ text: String) {
        pause?.cancel()
        guard !text.isEmpty else { return stop() }
        if sentAt.map({ $0.duration(to: .now) >= Self.refresh }) ?? true {
            sentAt = .now
            Task { await send(true) }
        }
        pause = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.idle)) != nil else { return }
            self?.stop()
        }
    }

    func stop() {
        pause?.cancel()
        pause = nil
        guard sentAt != nil else { return }
        sentAt = nil
        Task { await send(false) }
    }
}

struct ChatNotice: Equatable {
    enum Kind {
        case success
        case error
        case info
    }

    let id = UUID()
    let text: String
    let kind: Kind
}

struct ChatNoticeBanner: ViewModifier {
    @Environment(\.stadePalette) private var palette
    @Binding var notice: ChatNotice?

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let notice {
                HStack(spacing: 12) {
                    Icon(icon(notice.kind), size: 22)
                    Text(notice.text).typography(.bodyMedium).frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(tones(notice.kind).text.color)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(tones(notice.kind).fill.color, in: RoundedRectangle(cornerRadius: 20))
                .shadow(radius: 6)
                .padding(12)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("notice")
                .task(id: notice.id) {
                    AccessibilityNotification.Announcement(notice.text).post()
                    guard (try? await Task.sleep(for: .milliseconds(3500))) != nil else { return }
                    self.notice = nil
                }
            }
        }
        .animation(.easeOut(duration: 0.25), value: notice)
    }

    private func tones(_ kind: ChatNotice.Kind) -> (fill: TonePair, text: TonePair) {
        switch kind {
        case .success: (palette.primaryContainer, palette.onPrimaryContainer)
        case .error: (palette.errorContainer, palette.onErrorContainer)
        case .info: (palette.secondaryContainer, palette.onSecondaryContainer)
        }
    }

    private func icon(_ kind: ChatNotice.Kind) -> StadeIcon {
        switch kind {
        case .success: .checkCircle
        case .error: .error
        case .info: .info
        }
    }
}

extension View {
    func chatNotice(_ notice: Binding<ChatNotice?>) -> some View { modifier(ChatNoticeBanner(notice: notice)) }
}
