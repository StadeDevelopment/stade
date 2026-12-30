import StadeKit
import StadeUI
import SwiftUI

struct TopBar<Title: View, Actions: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    var tone: TonePair?
    var onBack: (() -> Void)?
    @ViewBuilder var title: Title
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 0) {
            if let onBack {
                Button(action: onBack) { Icon(.arrowBack, size: 24).frame(width: 48, height: 48).contentShape(Rectangle()) }
                    .accessibilityLabel(model.strings(.back))
                    .accessibilityIdentifier("back")
            }
            title.padding(.leading, onBack == nil ? 12 : 4).frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .buttonStyle(StadePressStyle())
        .foregroundStyle(palette.onBackground.color)
        .padding(.horizontal, 4)
        .frame(minHeight: 64)
        .background((tone ?? palette.surface).color, ignoresSafeAreaEdges: .top)
    }
}

extension TopBar where Title == BarTitle, Actions == EmptyView {
    init(_ text: String, tone: TonePair? = nil, onBack: (() -> Void)?) {
        self.init(tone: tone, onBack: onBack) { BarTitle(text: text) } actions: { EmptyView() }
    }
}

struct BarTitle: View {
    let text: String
    var style = TypeStyle.titleLarge

    var body: some View {
        Text(text)
            .typography(style)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("screenTitle")
    }
}

struct PillButton: View {
    @Environment(\.stadePalette) private var palette
    let icon: StadeIcon
    let label: String
    let identifier: String
    var badge = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Icon(icon, size: 20)
                .foregroundStyle(palette.onBackground.color)
                .frame(width: 40, height: 40)
                .background(palette.surfaceContainerHigh.color, in: Circle())
                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                .overlay(alignment: .bottomLeading) { CountBadge(count: badge).offset(x: -3, y: 3) }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

struct CountBadge: View {
    @Environment(\.stadePalette) private var palette
    let count: Int

    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : "\(count)")
                .typography(.labelSmall)
                .foregroundStyle(palette.onError.color)
                .padding(.horizontal, 4)
                .frame(minWidth: 18, minHeight: 18)
                .background(palette.error.color, in: Capsule())
        }
    }
}

struct IdentityHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @Environment(\.showsMyProfile) private var showsMyProfile

    var body: some View {
        if let identity = model.snapshot.identity {
            Button { showsMyProfile?.wrappedValue = true } label: {
                HStack(spacing: 10) {
                    MyAvatar(identity: identity)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Stade").typography(.titleMedium)
                        HStack(spacing: 6) {
                            Text(identity.nickname).typography(.labelSmall).foregroundStyle(palette.onSurfaceVariant.color)
                            OnionIndicator(size: 14)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                }
                .padding(.trailing, 8)
                .contentShape(Capsule())
            }
            .buttonStyle(StadePressStyle())
            .disabled(showsMyProfile == nil)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint(strings(.profileOpenAction))
            .accessibilityIdentifier("openProfile")
        }
    }
}

private struct ItemPop: ViewModifier, Animatable {
    nonisolated var reveal: Double
    let index: Int
    let count: Int

    nonisolated var animatableData: Double {
        get { reveal }
        set { reveal = newValue }
    }

    private var appear: Double {
        let center = Double(count - 1) / 2
        let start = 0.30 + 0.34 * abs(Double(index) - center) / max(center, 0.001)
        return min(max((reveal - start) / 0.36, 0), 1)
    }

    func body(content: Content) -> some View {
        let rest = appear - 1, pop = 1 + 3.4 * rest * rest * rest + 2.4 * rest * rest
        content
            .rotationEffect(.degrees((1 - pop) * 22))
            .scaleEffect(0.2 + 0.8 * pop)
            .offset(y: (1 - pop) * 26)
            .opacity(min(appear * 2, 1))
    }
}

private struct PillDrop: ViewModifier, Animatable {
    nonisolated var fall: Double
    nonisolated var impact: Double
    let height: CGFloat

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(fall, impact) }
        set { (fall, impact) = (newValue.first, newValue.second) }
    }

    func body(content: Content) -> some View {
        let stretch = 1 + 0.42 * (1 - fall)
        content
            .scaleEffect(x: 1 / stretch * (1 + 0.34 * 0.55 * impact), y: stretch * (1 - 0.34 * impact))
            .offset(y: -(1 - fall) * height * 2.2)
            .opacity(fall)
    }
}

struct HomeActionBar: View {
    static func clearance(label: CGFloat) -> CGFloat { 80 + max(label, 16) }
    private static let maximumWidth: CGFloat = 440
    private static let startWidth = 0.1
    private static var hasPlayed = false

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reveal = HomeActionBar.hasPlayed ? 1.0 : 0
    @State private var fall = HomeActionBar.hasPlayed ? 1.0 : 0
    @State private var impact = 0.0
    @State private var available: CGFloat?

    var body: some View {
        let destinations = HomeDestination.visible
        HStack(spacing: 0) {
            ForEach(Array(destinations.enumerated()), id: \.element) { index, destination in
                Group {
                    if destination == .add { create } else { item(destination) }
                }
                .modifier(ItemPop(reveal: reveal, index: index, count: destinations.count))
                .frame(maxWidth: .infinity)
            }
        }
        .background { selection(destinations) }
        .padding(8)
        .background(palette.surfaceContainerHigh.color, in: Capsule())
        .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
        .frame(maxWidth: min(available ?? Self.maximumWidth, Self.maximumWidth) * (Self.startWidth + (1 - Self.startWidth) * reveal))
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .task { await playIntro() }
    }

    private func playIntro() async {
        guard !Self.hasPlayed else { return }
        Self.hasPlayed = true
        guard !reduceMotion else {
            reveal = 1
            fall = 1
            return
        }
        withAnimation(.timingCurve(0.45, 0, 0.15, 1, duration: 1.15)) { reveal = 1 }
        try? await Task.sleep(for: .milliseconds(1150))
        withAnimation(.timingCurve(0.5, 0, 0.9, 0.62, duration: 0.36)) { fall = 1 }
        try? await Task.sleep(for: .milliseconds(360))
        withAnimation(.linear(duration: 0.09)) { impact = 1 }
        try? await Task.sleep(for: .milliseconds(90))
        withAnimation(.interpolatingSpring(stiffness: 200, damping: 14)) { impact = 0 }
    }

    @ViewBuilder private func selection(_ destinations: [HomeDestination]) -> some View {
        if let index = destinations.firstIndex(of: model.tab), model.tab != .add {
            GeometryReader { proxy in
                let width = proxy.size.width / CGFloat(destinations.count)
                let end = proxy.size.height / 2, inner = min(20, end)
                let shape = UnevenRoundedRectangle(
                    topLeadingRadius: index == 0 ? end : inner, bottomLeadingRadius: index == 0 ? end : inner,
                    bottomTrailingRadius: index == destinations.count - 1 ? end : inner,
                    topTrailingRadius: index == destinations.count - 1 ? end : inner
                )
                shape
                    .fill(palette.onBackground.color.opacity(0.10))
                    .overlay { shape.stroke(palette.onBackground.color.opacity(0.14), lineWidth: 1) }
                    .modifier(PillDrop(fall: fall, impact: impact, height: proxy.size.height))
                    .frame(width: width)
                    .padding(.leading, CGFloat(index) * width)
            }
            .transition(.opacity)
            .accessibilityHidden(true)
        }
    }

    private func item(_ destination: HomeDestination) -> some View {
        let isSelected = model.tab == destination
        return Button { withAnimation(.easeInOut(duration: 0.26)) { model.tab = destination } } label: {
            VStack(spacing: 3) {
                Icon(destination.icon, size: 21)
                Text(model.strings(destination.title)).typography(.labelSmall).lineLimit(1).minimumScaleFactor(0.6)
            }
            .foregroundStyle(isSelected ? palette.onBackground.color : palette.onSurfaceVariant.color)
            .padding(8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(destination.identifier)
    }

    private var create: some View {
        CreateButton(size: 46, icon: 25, isSelected: model.tab == .add) { creation in
            withAnimation(.easeInOut(duration: 0.26)) { model.create(creation) }
        }
    }
}

struct CreateButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var isOpen = false
    let size: CGFloat
    let icon: CGFloat
    let isSelected: Bool
    var isPlain = false
    var onRadar: (() -> Void)?
    let onChoose: (HomeCreation) -> Void

    var body: some View {
        let isFilled = !isPlain && (isSelected || isOpen)
        Button { isOpen = true } label: {
            Icon(.add, size: icon)
                .rotationEffect(.degrees(isOpen ? 135 : 0))
                .foregroundStyle(isPlain ? palette.onBackground.color : isFilled ? palette.onPrimary.color : palette.onPrimaryContainer.color)
                .frame(width: size, height: size)
                .background(isPlain ? .clear : isFilled ? palette.primary.color : palette.primaryContainer.color, in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .animation(.easeInOut(duration: 0.24), value: isOpen)
        .accessibilityLabel(model.strings(.createAction))
        .accessibilityIdentifier("create")
        .popover(isPresented: $isOpen) { menu.presentationCompactAdaptation(.popover) }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(HomeCreation.available, id: \.self) { creation in
                entry(model.strings(creation.title), creation.icon, creation.identifier) { onChoose(creation) }
            }
            if let onRadar {
                Divider()
                entry(model.strings(.radarTitle), .sensors, "openRadar", onRadar)
            }
        }
        .padding(.vertical, 8)
        .foregroundStyle(palette.onBackground.color)
        .background(palette.surfaceContainer.color, ignoresSafeAreaEdges: .all)
    }

    private func entry(_ title: String, _ icon: StadeIcon, _ identifier: String, _ action: @escaping () -> Void) -> some View {
        Button {
            isOpen = false
            action()
        } label: {
            HStack(spacing: 12) {
                Icon(icon, size: 24).foregroundStyle(palette.onSurfaceVariant.color)
                Text(title).typography(.labelLarge)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityIdentifier(identifier)
    }
}

struct SettingsGear: View {
    private static let rapid = 0.7
    private static let patience = 3

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turns = 0.0
    @State private var wobble = 0.0
    @State private var taps = 0
    @State private var lastTap = Date.distantPast
    @State private var isAnnoyed = false
    let isPill: Bool

    var body: some View {
        Button(action: open) {
            Icon(.settings, size: 20)
                .rotationEffect(.degrees(turns * 360 + wobble * 14))
                .foregroundStyle(isAnnoyed ? palette.error.color : isPill ? palette.onBackground.color : palette.onSurfaceVariant.color)
                .frame(width: isPill ? 40 : 38, height: isPill ? 40 : 38)
                .background(isPill ? palette.surfaceContainerHigh.color : .clear, in: Circle())
                .shadow(color: .black.opacity(isPill ? 0.18 : 0), radius: 2, y: 1)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .animation(.easeInOut(duration: 0.18), value: isAnnoyed)
        .overlay(alignment: .top) { if isAnnoyed { bubble } }
        .accessibilityLabel(model.strings(.settingsTitle))
        .accessibilityIdentifier("openSettings")
        .task(id: isAnnoyed) { await calmDown() }
    }

    private var isShowingSettings: Bool { !isPill && model.path.contains(.settings) }

    private var bubble: some View {
        VStack(spacing: 0) {
            Text(model.strings(.gearAnnoyed))
                .typography(.labelLarge)
                .lineLimit(1)
                .foregroundStyle(palette.onErrorContainer.color)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(palette.errorContainer.color, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("gearAnnoyed")
            Path { path in
                path.move(to: .zero)
                path.addLine(to: CGPoint(x: 12, y: 0))
                path.addLine(to: CGPoint(x: 6, y: 6))
                path.closeSubpath()
            }
            .fill(palette.errorContainer.color)
            .frame(width: 12, height: 6)
        }
        .fixedSize()
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
        .alignmentGuide(.top) { $0[.bottom] + 4 }
        .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
    }

    private func calmDown() async {
        guard isAnnoyed else { return }
        if !reduceMotion {
            for side in [1.0, -1, 1, -1, 1, -1, 0] {
                withAnimation(.linear(duration: 0.07)) { wobble = side }
                try? await Task.sleep(for: .milliseconds(70))
            }
        }
        try? await Task.sleep(for: .milliseconds(1600))
        isAnnoyed = false
        taps = 0
    }

    private func open() {
        let now = Date.now
        taps = now.timeIntervalSince(lastTap) <= Self.rapid ? taps + 1 : 1
        lastTap = now
        if isShowingSettings, taps >= Self.patience {
            isAnnoyed = true
            return
        }
        guard !reduceMotion else { return model.show(.settings) }
        withAnimation(.easeInOut(duration: 0.4)) { turns += 1 } completion: {
            if model.isUnlocked, !isAnnoyed { model.show(.settings) }
        }
    }
}

private struct HomeBarClearance: ViewModifier {
    @ScaledMetric(relativeTo: .caption2) private var label: CGFloat = 16
    let isNeeded: Bool

    func body(content: Content) -> some View { content.padding(.bottom, isNeeded ? HomeActionBar.clearance(label: label) : 0) }
}

extension View {
    func homeBarClearance(_ isNeeded: Bool = true) -> some View { modifier(HomeBarClearance(isNeeded: isNeeded)) }
}
