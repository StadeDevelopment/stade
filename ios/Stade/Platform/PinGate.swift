import StadeKit
import StadeUI
import SwiftUI

struct GateBiometrics {
    enum Answer: Equatable {
        case confirmed
        case refused(String)
        case cancelled
    }

    let title: String
    let symbol: String
    let ask: () async -> Answer
}

struct PinGate<Content: View>: View {
    @State private var isOpen: Bool
    private let biometrics: GateBiometrics?
    private let onBack: (() -> Void)?
    private let verify: (String) async -> Bool
    private let content: Content

    init(
        isRequired: Bool, biometrics: GateBiometrics? = nil, onBack: (() -> Void)? = nil,
        verify: @escaping (String) async -> Bool, @ViewBuilder content: () -> Content
    ) {
        self.biometrics = biometrics
        self.onBack = onBack
        _isOpen = State(initialValue: !isRequired)
        self.verify = verify
        self.content = content()
    }

    var body: some View {
        if isOpen { content } else {
            PinGateEntry(biometrics: biometrics, verify: verify) { isOpen = true }
                .safeAreaInset(edge: .top, spacing: 0) { if let onBack { TopBar("", tone: nil, onBack: onBack) } }
        }
    }
}

private struct PinGateEntry: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pin = ""
    @State private var isWrong = false
    @State private var isVerifying = false
    @State private var shake: CGFloat = 0
    @State private var notice: String?
    @State private var asks = false
    let biometrics: GateBiometrics?
    let verify: (String) async -> Bool
    let onVerified: () -> Void

    var body: some View {
        GeometryReader { area in
            ScrollView {
                VStack(spacing: 0) {
                    Icon(.lock, size: 30)
                        .foregroundStyle(palette.primary.color)
                        .frame(width: 64, height: 64)
                        .background(PlatformTone.primaryContainer, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .accessibilityHidden(true)
                    Text(strings(.enterCurrentPinTitle)).typography(.titleLarge).foregroundStyle(palette.onBackground.color)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 20)
                    Text(strings(.enterCurrentPinSubtitle)).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color)
                        .padding(.top, 6)
                    dots.frame(height: 24).offset(x: shake).padding(.top, 28)
                    Text(isWrong ? strings(.wrongCurrentPin) : notice ?? " ")
                        .typography(.bodySmall, weight: .medium)
                        .foregroundStyle(palette.error.color)
                        .accessibilityHidden(!isWrong && notice == nil)
                        .accessibilityIdentifier("gateError")
                        .padding(.vertical, 10)
                    keypad.padding(.top, 10)
                    if let biometrics {
                        Button { Task { await ask(biometrics) } } label: {
                            Label(biometrics.title, systemImage: biometrics.symbol)
                        }
                        .buttonStyle(.action(.text))
                        .disabled(isVerifying || asks)
                        .accessibilityIdentifier("gateBiometrics")
                        .padding(.top, 16)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(palette.background.color)
        .onDisappear { pin = "" }
        .task {
            guard let biometrics, (try? await Task.sleep(for: .milliseconds(220))) != nil else { return }
            await ask(biometrics)
        }
    }

    @ViewBuilder private var dots: some View {
        if isVerifying { ProgressView() } else {
            HStack(spacing: 10) {
                ForEach(0..<min(max(pin.count, PinPolicy.minimumLength), 8), id: \.self) { index in
                    Circle()
                        .fill(isWrong ? palette.error.color : index < pin.count ? palette.primary.color : palette.outline.color)
                        .frame(width: 14, height: 14)
                }
                if pin.count > 8 { Text("+\(pin.count - 8)").typography(.bodySmall).foregroundStyle(palette.primary.color) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("PIN")
            .accessibilityValue("\(pin.count)")
        }
    }

    private var keypad: some View {
        VStack(spacing: 12) {
            ForEach(0..<3) { row in
                HStack(spacing: 12) { ForEach(1..<4) { digit(String(row * 3 + $0)) } }
            }
            HStack(spacing: 12) {
                let canSubmit = PinPolicy.accepts(pin) && accepts
                Button(action: submit) {
                    key(canSubmit ? palette.primary.color : palette.surfaceContainerHigh.color) {
                        Icon(.check, size: 24).foregroundStyle(canSubmit ? palette.onPrimary.color : palette.onSurfaceVariant.color)
                    }
                }
                .disabled(!canSubmit)
                .accessibilityLabel(strings(.confirmAction))
                .accessibilityIdentifier("gateSubmit")
                digit("0")
                Button { if !pin.isEmpty { pin.removeLast() } } label: {
                    key(palette.surfaceContainerHigh.color) { Icon(.backspace, size: 22) }
                }
                .disabled(!accepts)
                .accessibilityLabel(strings(.backspaceAction))
                .accessibilityIdentifier("gateDelete")
            }
        }
        .buttonStyle(StadePressStyle())
        .foregroundStyle(palette.onBackground.color)
        .sensoryFeedback(.selection, trigger: pin)
    }

    private var accepts: Bool { !isVerifying && !isWrong }

    private func digit(_ digit: String) -> some View {
        Button {
            guard accepts, pin.count < PinPolicy.maximumLength else { return }
            notice = nil
            pin += digit
            if pin.count == PinPolicy.maximumLength { submit() }
        } label: {
            key(palette.surfaceContainerHigh.color) { Text(digit).font(.system(size: 24)) }
        }
        .accessibilityIdentifier("gate" + digit)
    }

    private func key(_ tone: Color, @ViewBuilder _ content: () -> some View) -> some View {
        content().font(.system(size: 20, weight: .medium)).frame(width: 68, height: 68).background(tone, in: Circle()).contentShape(Circle())
    }

    private func ask(_ biometrics: GateBiometrics) async {
        guard !asks, !isVerifying else { return }
        asks = true
        defer { asks = false }
        switch await biometrics.ask() {
        case .confirmed: onVerified()
        case .refused(let reason): notice = reason
        case .cancelled: break
        }
    }

    private func submit() {
        guard PinPolicy.accepts(pin), accepts else { return }
        let entered = pin
        isVerifying = true
        Task {
            let isRight = await verify(entered)
            isVerifying = false
            guard !isRight else { return onVerified() }
            isWrong = true
            if !reduceMotion {
                for offset in [-12, 12, -10, 10, -6, 6, 0] as [CGFloat] {
                    withAnimation(.linear(duration: 0.055)) { shake = offset }
                    try? await Task.sleep(for: .milliseconds(55))
                }
            }
            try? await Task.sleep(for: .milliseconds(700))
            pin = ""
            isWrong = false
        }
    }
}
