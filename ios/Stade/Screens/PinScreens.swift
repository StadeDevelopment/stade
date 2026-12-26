import StadeKit
import StadeUI
import SwiftUI

struct PinDots: View {
    private static let maximumDots = 8

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let count: Int
    let isInvalid: Bool
    let isBusy: Bool

    var body: some View {
        HStack(spacing: 10) {
            if isBusy { ProgressView() } else { dots }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(.accessibility, Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("PIN")
        .accessibilityValue(model.strings(.digitsEntered, count))
        .accessibilityIdentifier("pinDots")
    }

    @ViewBuilder private var dots: some View {
        ForEach(0..<min(max(count, PinPolicy.minimumLength), Self.maximumDots), id: \.self) { index in
            let isFilled = index < count
            Circle()
                .fill(isInvalid ? palette.error.color : isFilled ? palette.primary.color : palette.outlineVariant.color)
                .frame(width: isFilled ? 16 : 14, height: isFilled ? 16 : 14)
        }
        if count > Self.maximumDots {
            Text("+\(count - Self.maximumDots)")
                .typography(.labelMedium)
                .foregroundStyle(isInvalid ? palette.error.color : palette.primary.color)
        }
    }
}

struct Keypad: View {
    struct Cancel {
        let title: String
        let identifier: String
        let action: () -> Void
    }

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var order = KeypadOrder.standard
    @Binding var pin: String
    var limit = PinPolicy.maximumLength
    var isDisabled = false
    var offersSubmit = true
    var isScrambled = false
    var cancel: Cancel?
    let onSubmit: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            ForEach(0..<3) { row in
                HStack(spacing: 14) { ForEach(order[row * 3..<row * 3 + 3], id: \.self, content: digit) }
            }
            HStack(spacing: 14) {
                corner
                digit(order[9])
                Button { if !pin.isEmpty { pin.removeLast() } } label: {
                    key(palette.surfaceContainerHigh.color) { Icon(.backspace, size: 24) }
                }
                .buttonStyle(StadePressStyle())
                .disabled(isDisabled)
                .accessibilityLabel(model.strings(.deleteDigit))
                .accessibilityIdentifier("deleteDigit")
            }
        }
        .foregroundStyle(palette.onBackground.color)
        .onAppear { order = KeypadOrder.digits(scrambled: isScrambled) }
        .onDisappear { pin = "" }
    }

    @ViewBuilder private var corner: some View {
        if offersSubmit, !isDisabled, PinPolicy.accepts(pin) {
            Button(action: onSubmit) {
                key(palette.primary.color) { Icon(.check, size: 24).foregroundStyle(palette.onPrimary.color) }
            }
            .buttonStyle(StadePressStyle())
            .accessibilityLabel(model.strings(.confirm))
            .accessibilityIdentifier("submitPin")
        } else if let cancel {
            Button(action: cancel.action) {
                key(palette.surfaceContainerHigh.color) {
                    Text(cancel.title).typography(.labelLarge).lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal, 6)
                }
            }
            .buttonStyle(StadePressStyle())
            .disabled(isDisabled)
            .accessibilityIdentifier(cancel.identifier)
        } else {
            Color.clear.frame(width: 72, height: 72).accessibilityHidden(true)
        }
    }

    private func digit(_ digit: String) -> some View {
        Button { if pin.count < limit { pin += digit } } label: {
            key(palette.surfaceContainerHigh.color) { Text(digit).typography(.headlineSmall).minimumScaleFactor(0.5) }
        }
        .buttonStyle(StadePressStyle())
        .disabled(isDisabled)
        .keyboardShortcut(KeyEquivalent(Character(digit)), modifiers: [])
        .sensoryFeedback(.selection, trigger: pin)
    }

    private func key(_ tone: Color, @ViewBuilder _ content: () -> some View) -> some View {
        content().frame(width: 72, height: 72).background(tone, in: Circle()).contentShape(Circle())
    }
}

struct EntryScreen<Content: View>: View {
    @Environment(\.stadePalette) private var palette
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { area in
            ScrollView {
                VStack(spacing: 0) { content }
                    .multilineTextAlignment(.center)
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
    }
}

struct PinPrompt<Extra: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pin = ""
    @State private var shakes = 0
    let title: String?
    let message: String
    var tip: String?
    var error: String?
    var attempt = 0
    var isBusy = false
    var isBlocked = false
    var isScrambled = false
    var expected: Int?
    var cancel: Keypad.Cancel?
    let onEdit: () -> Void
    let onSubmit: (String) -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        EntryScreen {
            BrandMark(size: title == nil ? 72 : 64).padding(.bottom, title == nil ? 6 : 14)
            if let title {
                Text(title).typography(.titleLarge).padding(.bottom, 6).accessibilityAddTraits(.isHeader).accessibilityIdentifier("pinTitle")
            }
            Text(message).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color).frame(maxWidth: 360)
            if let tip { Text(tip).typography(.labelMedium).foregroundStyle(palette.primary.color).frame(maxWidth: 320).padding(.top, 10) }
            PinDots(count: pin.count, isInvalid: error != nil, isBusy: isBusy)
                .modifier(Shake(progress: CGFloat(shakes)))
                .padding(.top, title == nil ? 18 : 14)
            ZStack {
                if let error {
                    Text(error)
                        .typography(.labelMedium)
                        .foregroundStyle(palette.error.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("error")
                }
            }
            .frame(minHeight: 20)
            .padding(.bottom, title == nil ? 20 : 16)
            Keypad(
                pin: $pin, limit: expected ?? PinPolicy.maximumLength, isDisabled: isBusy || isBlocked,
                offersSubmit: expected == nil, isScrambled: isScrambled, cancel: cancel, onSubmit: submit
            )
            extra
        }
        .onChange(of: pin) { old, new in
            guard new.count > old.count else { return }
            onEdit()
            if new.count >= expected ?? PinPolicy.maximumLength { submit() }
        }
        .onChange(of: attempt) { _, _ in
            pin = ""
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 0.35)) { shakes += 1 }
        }
    }

    private func submit() {
        let entered = pin
        guard PinPolicy.accepts(entered), !isBusy, !isBlocked else { return }
        pin = ""
        onSubmit(entered)
    }
}

private struct Shake: GeometryEffect {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(progress * .pi * 6), y: 0))
    }
}

struct NewPinScreen: View {
    enum Purpose {
        case unlock
        case duress
    }

    private enum Step: Hashable {
        case current
        case new(current: String)
        case confirmation(current: String, new: String)
    }

    @Environment(AppModel.self) private var model
    @State private var step = Step.current
    @State private var error: TextKey?
    @State private var attempt = 0
    @State private var working = false
    let purpose: Purpose

    var body: some View {
        prompt.navigationBarBackButtonHidden(working)
    }

    @ViewBuilder private var prompt: some View {
        switch step {
        case .current:
            pinPrompt(.currentPinTitle, model.strings(.currentPinSubtitle), submit: verify)
        case .new(let current):
            pinPrompt(
                purpose == .duress ? .duressPinNewTitle : .newPinTitle,
                purpose == .duress
                    ? model.strings(.duressPinNewSubtitle)
                    : model.strings(.newPinSubtitle, PinPolicy.minimumLength, PinPolicy.maximumLength)
            ) { advance(to: .confirmation(current: current, new: $0)) }
        case .confirmation(let current, let new):
            pinPrompt(
                purpose == .duress ? .duressPinConfirmTitle : .confirmPinTitle, model.strings(.confirmPinSubtitle), expected: new.count
            ) { repeated in
                if repeated == new { save(current: current, new: new) } else { refuse(.pinMismatch) }
            }
        }
    }

    private func pinPrompt(
        _ title: TextKey, _ message: String, expected: Int? = nil, submit: @escaping (String) -> Void
    ) -> some View {
        PinPrompt(
            title: model.strings(title), message: message, error: error.map { model.strings($0) }, attempt: attempt, isBusy: working,
            expected: expected, cancel: Keypad.Cancel(title: model.strings(.cancel), identifier: "cancel") { model.back() },
            onEdit: { error = nil }, onSubmit: submit
        ) { EmptyView() }
            .id(step)
    }

    private func advance(to next: Step) {
        error = nil
        step = next
    }

    private func refuse(_ reason: TextKey) {
        error = reason
        attempt += 1
    }

    private func verify(_ entered: String) {
        working = true
        Task {
            let result = await model.confirm(pin: entered)
            working = false
            if result == .done { advance(to: .new(current: entered)) } else { refuse(result == .wrongPin ? .currentPinWrong : .operationFailed) }
        }
    }

    private func save(current: String, new: String) {
        working = true
        Task {
            let result = switch purpose {
            case .unlock: await model.changePin(current: current, new: new)
            case .duress: await model.setDuressPin(new, current: current)
            }
            working = false
            switch result {
            case .done: model.back()
            case .pinsMustDiffer:
                advance(to: .new(current: current))
                refuse(.pinsMustDiffer)
            case .wrongPin, .cancelled, .failed:
                advance(to: .current)
                refuse(result == .wrongPin ? .currentPinWrong : .operationFailed)
            }
        }
    }
}

struct BiometricScreen: View {
    @Environment(AppModel.self) private var model
    @State private var error: TextKey?
    @State private var attempt = 0
    @State private var working = false

    var body: some View {
        let name = model.biometricAvailability.name
        PinPrompt(
            title: model.strings(.unlockWith, name), message: model.strings(.biometricNeedsPin, name),
            error: error.map { model.strings($0) }, attempt: attempt, isBusy: working,
            cancel: Keypad.Cancel(title: model.strings(.cancel), identifier: "cancel") { model.back() },
            onEdit: { error = nil }, onSubmit: enable
        ) { EmptyView() }
    }

    private func enable(_ entered: String) {
        working = true
        Task {
            let result = await model.enableBiometrics(pin: entered)
            working = false
            switch result {
            case .done: model.back()
            case .cancelled: break
            case .wrongPin, .pinsMustDiffer, .failed:
                error = result == .wrongPin ? .currentPinWrong : .operationFailed
                attempt += 1
            }
        }
    }
}
