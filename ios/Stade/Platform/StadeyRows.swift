import StadeKit
import StadeUI
import SwiftUI

struct StadeyRoute: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            TopBar(tone: palette.surfaceContainerHighest, onBack: model.back) { StadeyTitle() } actions: { EmptyView() }
            StadeyScreen()
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .navigationTitle("Stadey")
    }
}

struct StadeyRow: View {
    @Environment(AppModel.self) private var model
    @State private var showsActions = false
    @State private var hides = false

    var body: some View {
        if model.snapshot.settings.platform.stadeyVisible {
            HStack(spacing: 16) {
                StadeyAvatar(size: 52)
                StadeyNames(style: .titleMedium)
            }
            .padding(16)
            .contentShape(Rectangle())
            .onTapGesture { model.open(.stadey) }
            .onLongPressGesture { showsActions = true }
            .sensoryFeedback(.impact, trigger: showsActions) { _, shown in shown }
            .modifier(StadeyAccess(hides: $hides, isSelected: false) { model.open(.stadey) })
            .dialog(isPresented: $showsActions) {
                DialogCard {
                    StadeyAvatar(size: 56)
                    Text("Stadey").typography(.titleLarge).accessibilityAddTraits(.isHeader)
                    Button {
                        showsActions = false
                        Task {
                            try? await Task.sleep(for: .seconds(0.35))
                            hides = true
                        }
                    } label: { Label { Text(model.strings(.hideStadeyAction)) } icon: { Icon(.visibilityOff, size: 20) } }
                        .buttonStyle(.action(.tonal, fills: true))
                        .accessibilityIdentifier("hideStadey")
                }
            }
            .stadeyVisibility($hides, purpose: .hide)
        }
    }
}

struct PanelStadeyRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var hides = false

    var body: some View {
        if model.snapshot.settings.platform.stadeyVisible {
            let isSelected = model.path.last == .stadey
            HStack(spacing: 0) {
                Capsule().fill(isSelected ? palette.primary.color : .clear).frame(width: 3, height: 36).padding(.trailing, 8)
                StadeyAvatar(size: 42).padding(.trailing, 12)
                StadeyNames(style: .bodyLarge)
            }
            .padding(10)
            .background(isSelected ? palette.surfaceContainerHigh.color : .clear, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .onTapGesture { model.show(.stadey) }
            .contextMenu {
                Button { hides = true } label: { Label { Text(model.strings(.hideStadeyAction)) } icon: { Icon(.visibilityOff, size: 24) } }
            }
            .modifier(StadeyAccess(hides: $hides, isSelected: isSelected) { model.show(.stadey) })
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .stadeyVisibility($hides, purpose: .hide)
        }
    }
}

private struct StadeyNames: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let style: TypeStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("Stadey").typography(style, weight: .semibold)
                BotBadge()
            }
            Text(model.strings(.stadeyRowSubtitle)).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color.opacity(0.8))
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct StadeyAccess: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var hides: Bool
    let isSelected: Bool
    let open: () -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Stadey, " + model.strings(.stadeyRowSubtitle))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, open)
            .accessibilityAction(named: model.strings(.hideStadeyAction)) { hides = true }
            .accessibilityIdentifier("stadey")
    }
}

extension View {
    func stadeyVisibility(_ isPresented: Binding<Bool>, purpose: StadeyDialog.Purpose) -> some View {
        modifier(StadeyVisibility(isPresented: isPresented, purpose: purpose))
    }
}

private struct StadeyVisibility: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool
    let purpose: StadeyDialog.Purpose

    func body(content: Content) -> some View {
        content.dialog(isPresented: $isPresented) {
            StadeyDialog(purpose: purpose) { isPresented = false } onConfirm: {
                isPresented = false
                if purpose == .hide { model.path.removeAll { $0 == .stadey } }
                model.setting(\.stadeyVisible).wrappedValue = purpose == .activate
            }
        }
    }
}
