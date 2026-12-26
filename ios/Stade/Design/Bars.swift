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
    @Environment(\.openMyProfile) private var openMyProfile

    var body: some View {
        if let identity = model.snapshot.identity {
            Button { openMyProfile?() } label: {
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
                }
                .padding(.trailing, 8)
                .contentShape(Capsule())
            }
            .buttonStyle(StadePressStyle())
            .disabled(openMyProfile == nil)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint(strings(.profileOpenAction))
            .accessibilityIdentifier("openProfile")
        }
    }
}

struct HomeActionBar: View {
    static let clearance: CGFloat = 96
    private static let maximumWidth: CGFloat = 440

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette

    var body: some View {
        let destinations = HomeDestination.visible
        HStack(spacing: 0) {
            ForEach(destinations, id: \.self) { destination in
                Group {
                    if destination == .add { create } else { item(destination) }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .background { selection(destinations) }
        .padding(8)
        .background(palette.surfaceContainerHigh.color, in: Capsule())
        .shadow(color: .black.opacity(0.22), radius: 8, y: 4)
        .frame(maxWidth: Self.maximumWidth)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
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
    let size: CGFloat
    let icon: CGFloat
    let isSelected: Bool
    let onChoose: (HomeCreation) -> Void

    var body: some View {
        Menu {
            ForEach(HomeCreation.available, id: \.self) { creation in
                Button { onChoose(creation) } label: { Label { Text(model.strings(creation.title)) } icon: { Icon(creation.icon, size: 24) } }
                    .accessibilityIdentifier(creation.identifier)
            }
        } label: {
            Icon(.add, size: icon)
                .foregroundStyle(isSelected ? palette.onPrimary.color : palette.onPrimaryContainer.color)
                .frame(width: size, height: size)
                .background(isSelected ? palette.primary.color : palette.primaryContainer.color, in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(model.strings(.createAction))
        .accessibilityIdentifier("create")
    }
}

struct SettingsGear: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turns = 0.0
    let isPill: Bool

    var body: some View {
        Button(action: open) {
            Icon(.settings, size: 20)
                .rotationEffect(.degrees(turns * 360))
                .foregroundStyle(isPill ? palette.onBackground.color : palette.onSurfaceVariant.color)
                .frame(width: isPill ? 40 : 38, height: isPill ? 40 : 38)
                .background(isPill ? palette.surfaceContainerHigh.color : .clear, in: Circle())
                .shadow(color: .black.opacity(isPill ? 0.18 : 0), radius: 2, y: 1)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(model.strings(.settingsTitle))
        .accessibilityIdentifier("openSettings")
    }

    private func open() {
        guard !reduceMotion else { return model.show(.settings) }
        withAnimation(.easeInOut(duration: 0.4)) { turns += 1 } completion: { if model.isUnlocked { model.show(.settings) } }
    }
}
