import StadeKit
import StadeUI
import SwiftUI

struct Row<Trailing: View>: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    var subtitle: String?
    var icon: StadeIcon?
    var tint: Color?
    var position = GroupPosition.single
    var destructive = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 14) {
            if let icon {
                let tone = tint ?? (destructive ? palette.error.color : palette.onSurfaceVariant.color)
                Icon(icon, size: 21)
                    .foregroundStyle(tone)
                    .frame(width: 42, height: 42)
                    .background(tone.opacity(0.12), in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).typography(.titleMedium).foregroundStyle(destructive ? palette.error.color : palette.onBackground.color)
                if let subtitle { Text(subtitle).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color) }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 68)
        .background(palette.surfaceContainerHigh.color, in: position.shape)
        .contentShape(position.shape)
    }
}

extension Row where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, icon: StadeIcon? = nil, tint: Color? = nil, position: GroupPosition = .single) {
        self.init(title: title, subtitle: subtitle, icon: icon, tint: tint, position: position) { EmptyView() }
    }
}

struct SectionLabel: View {
    @Environment(\.stadePalette) private var palette
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .typography(.labelMedium)
            .foregroundStyle(palette.onSurfaceVariant.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 12)
            .padding(.top, 20)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

struct Panel<Content: View>: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    var tone: TonePair?
    var top: CGFloat = 0
    var bottom: CGFloat = 32
    @ViewBuilder let content: Content

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            TopBar(title, tone: tone ?? palette.primaryContainer) { model.back() }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) { content }
                    .padding(.horizontal, 16)
                    .padding(.top, top)
                    .padding(.bottom, bottom)
                    .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(title)
    }
}

struct OutlinedField<Trailing: View>: View {
    @Environment(\.stadePalette) private var palette
    @FocusState private var isFocused: Bool
    let title: String
    var placeholder = ""
    @Binding var text: String
    let identifier: String
    var icon: StadeIcon?
    var height: CGFloat = 56
    var isMultiline = false
    var lines = 1...3
    var isSecret = false
    var isInvalid = false
    var capitalization = TextInputAutocapitalization.never
    var keyboard = UIKeyboardType.default
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let floats = isFocused || !text.isEmpty
        HStack(alignment: isMultiline ? .top : .center, spacing: 4) {
            if let icon {
                Icon(icon, size: 24).foregroundStyle(palette.onSurfaceVariant.color).padding(.trailing, 12).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                if floats { Text(title).typography(.labelMedium).foregroundStyle(accent).accessibilityHidden(true) }
                field(floats ? placeholder : "")
                    .overlay(alignment: .leading) {
                        if !floats {
                            Text(title)
                                .foregroundStyle(palette.onSurfaceVariant.color)
                                .lineLimit(2)
                                .minimumScaleFactor(0.4)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .typography(.bodyLarge)
                    .focused($isFocused)
                    .textInputAutocapitalization(capitalization)
                    .autocorrectionDisabled()
                    .keyboardType(keyboard)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier(identifier)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            trailing
        }
        .padding(.leading, icon == nil ? 16 : 12)
        .padding(.trailing, 6)
        .frame(minHeight: height, alignment: isMultiline ? .top : .center)
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(accent, lineWidth: isFocused ? 2 : 1) }
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
    }

    private var accent: Color {
        isInvalid ? palette.error.color : isFocused ? palette.primary.color : palette.outline.color
    }

    @ViewBuilder private func field(_ prompt: String) -> some View {
        let prompt = Text(prompt).foregroundStyle(palette.onSurfaceVariant.color)
        if isSecret {
            SecureField("", text: $text, prompt: prompt).frame(minHeight: 28)
        } else if isMultiline {
            TextField("", text: $text, prompt: prompt, axis: .vertical).lineLimit(lines)
        } else {
            TextField("", text: $text, prompt: prompt)
        }
    }
}

extension OutlinedField where Trailing == EmptyView {
    init(
        title: String, text: Binding<String>, identifier: String, icon: StadeIcon? = nil, isSecret: Bool = false, isInvalid: Bool = false,
        capitalization: TextInputAutocapitalization = .never, keyboard: UIKeyboardType = .default
    ) {
        self.init(
            title: title, text: text, identifier: identifier, icon: icon, isSecret: isSecret, isInvalid: isInvalid,
            capitalization: capitalization, keyboard: keyboard
        ) { EmptyView() }
    }
}

struct RowButton<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var icon: StadeIcon?
    var tint: Color?
    var position = GroupPosition.single
    var destructive = false
    var identifier: String?
    let action: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        Button(action: action) {
            Row(
                title: title, subtitle: subtitle, icon: icon, tint: tint,
                position: position, destructive: destructive, trailing: trailing
            )
        }
        .buttonStyle(StadePressStyle())
        .accessibilityIdentifier(identifier ?? title)
    }
}

struct Chevron: View {
    @Environment(\.stadePalette) private var palette

    var body: some View {
        Icon(.chevronRight, size: 20).foregroundStyle(palette.onSurfaceVariant.color).accessibilityHidden(true)
    }
}

struct ToggleRow: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    var subtitle: String?
    var icon: StadeIcon?
    var tint: Color?
    @Binding var isOn: Bool
    var position = GroupPosition.single
    var identifier: String?

    var body: some View {
        Row(title: title, subtitle: subtitle, icon: icon, tint: tint, position: position) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(TrackToggleStyle())
                .accessibilityIdentifier(identifier ?? title)
        }
    }
}

struct TrackToggleStyle: ToggleStyle {
    @Environment(\.stadePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        Button { withAnimation(.easeOut(duration: 0.18)) { configuration.isOn.toggle() } } label: {
            Capsule()
                .fill(isOn ? palette.primary.color : palette.surfaceContainerHighest.color)
                .overlay { if !isOn { Capsule().strokeBorder(palette.outline.color, lineWidth: 2) } }
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(isOn ? palette.onPrimary.color : palette.outline.color)
                        .frame(width: isOn ? 24 : 16, height: isOn ? 24 : 16)
                        .padding(.horizontal, isOn ? 4 : 8)
                }
                .frame(width: 52, height: 32)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}
