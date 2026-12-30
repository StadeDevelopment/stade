import StadeKit
import StadeUI
import SwiftUI

struct StadeyAvatar: View {
    let size: CGFloat

    var body: some View {
        Avatar(name: "Stadey", key: Data(), size: size, icon: .smartToy)
    }
}

struct BotBadge: View {
    var body: some View {
        Text("BOT")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(TonePair(0x3b82f6, 0x3b82f6).color, in: RoundedRectangle(cornerRadius: 4))
    }
}

struct StadeyScreen: View {
    private struct Bubble: Identifiable {
        let id: Int
        let text: String
        let isQuestion: Bool
        var link: URL?
    }

    private static let topics: [(AppText, AppText)] = [
        (.stadeyFaqAddFriendsQuestion, .stadeyFaqAddFriendsAnswer), (.stadeyFaqSecurityQuestion, .stadeyFaqSecurityAnswer),
        (.stadeyFaqGroupsStadiumsQuestion, .stadeyFaqGroupsStadiumsAnswer), (.stadeyFaqMediaQuestion, .stadeyFaqMediaAnswer),
        (.stadeyFaqNetworkingQuestion, .stadeyFaqNetworkingAnswerIOS), (.stadeyFaqLockdownQuestion, .stadeyFaqLockdownAnswerIOS)
    ]
    static var answers: [AppText] { topics.map(\.1) }
    private static let support = URL(string: "https://discord.gg/stade")

    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    @State private var bubbles = [Bubble]()

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 8) {
                    bubble(Bubble(id: -1, text: strings(.stadeyIntro), isQuestion: false))
                    ForEach(bubbles) { bubble($0) }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .onChange(of: bubbles.count) { _, count in withAnimation { reader.scrollTo(count - 1, anchor: .bottom) } }
        }
        .background(palette.background.color)
        .safeAreaInset(edge: .bottom, spacing: 0) { topics }
    }

    private var topics: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Self.topics, id: \.0) { question, answer in
                    chip(strings(question)) {
                        add(strings(question), isQuestion: true)
                        add(strings(answer), isQuestion: false)
                    }
                    .accessibilityIdentifier(question.rawValue)
                }
                chip(strings(.stadeySupportLabel), brand: Image(.brandDiscord)) { add(strings(.stadeySupportAnswer), isQuestion: false, link: Self.support) }
                    .accessibilityIdentifier("stadeySupport")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .scrollIndicators(.hidden)
        .background(palette.surfaceContainerHighest.color)
    }

    private func chip(_ title: String, brand: Image? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                brand?.resizable().scaledToFit().frame(width: 16, height: 16).accessibilityHidden(true)
                Text(title)
            }
                .typography(.titleSmall, weight: .medium)
                .foregroundStyle(palette.onBackground.color)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .overlay { Capsule().strokeBorder(palette.outline.color) }
                .contentShape(Capsule())
        }
        .buttonStyle(StadePressStyle())
    }

    private func bubble(_ bubble: Bubble) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(bubble.text).foregroundStyle(bubble.isQuestion ? palette.onPrimary.color : palette.onBackground.color)
            if let link = bubble.link {
                Link("Discord", destination: link).underline().foregroundStyle(palette.primary.color).frame(minHeight: 44)
            }
        }
        .typography(.bodyMedium)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            bubble.isQuestion ? palette.primary.color : palette.surfaceContainerHighest.color,
            in: UnevenRoundedRectangle(
                topLeadingRadius: 18, bottomLeadingRadius: bubble.isQuestion ? 18 : 4,
                bottomTrailingRadius: bubble.isQuestion ? 4 : 18, topTrailingRadius: 18
            )
        )
        .frame(maxWidth: 320, alignment: bubble.isQuestion ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: bubble.isQuestion ? .trailing : .leading)
        .id(bubble.id)
    }

    private func add(_ text: String, isQuestion: Bool, link: URL? = nil) {
        bubbles.append(Bubble(id: bubbles.count, text: text, isQuestion: isQuestion, link: link))
    }
}

struct StadeyTitle: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    var avatarSize: CGFloat = 38

    var body: some View {
        HStack(spacing: 10) {
            StadeyAvatar(size: avatarSize)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text("Stadey").typography(.titleMedium).foregroundStyle(palette.onBackground.color)
                    BotBadge()
                }
                Text(strings(.stadeyRowSubtitle)).typography(.labelSmall).foregroundStyle(palette.onSurfaceVariant.color)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct StadeyDialog: View {
    enum Purpose {
        case hide
        case activate
    }

    @Environment(\.appStrings) private var strings
    let purpose: Purpose
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        PlatformDialog(
            title: strings(purpose == .hide ? .hideStadeyDialogTitle : .activateStadeyDialogTitle),
            icon: purpose == .hide ? .visibilityOff : .smartToy,
            dismiss: .init(title: strings(.cancel), identifier: "stadeyCancel", perform: onCancel),
            confirm: .init(
                title: strings(purpose == .hide ? .hideStadeyConfirm : .activateStadeyConfirm), identifier: "stadeyConfirm",
                perform: onConfirm
            ),
            onOutsideTap: onCancel
        ) { Text(strings(purpose == .hide ? .hideStadeyDialogBody : .activateStadeyDialogBody)) }
    }
}

struct PeekingStadey: View {
    private static let size = CGSize(width: 108, height: 120)
    private static let shownFraction = 0.72

    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0.0

    var body: some View {
        let towardsScreen: CGFloat = direction == .rightToLeft ? -1 : 1
        Image("StadeyOnion")
            .resizable()
            .scaledToFit()
            .frame(width: Self.size.width, height: Self.size.height)
            .rotationEffect(.degrees(-9 * shown * towardsScreen), anchor: towardsScreen > 0 ? .trailing : .leading)
            .offset(x: towardsScreen * Self.size.width * (1 - Self.shownFraction * shown))
            .opacity(shown == 0 ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task {
                guard !reduceMotion else { return }
                try? await Task.sleep(for: .milliseconds(450))
                withAnimation(.spring(response: 0.6, dampingFraction: 0.5)) { shown = 1 }
                try? await Task.sleep(for: .milliseconds(2500))
                withAnimation(.easeInOut(duration: 0.62)) { shown = 0 }
            }
    }
}
