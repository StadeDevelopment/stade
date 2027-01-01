import StadeKit
import StadeUI
import SwiftUI
import UIKit

struct WindowBridge: UIViewRepresentable {
    let style: UIUserInterfaceStyle
    let strings: StadeTexts

    func makeUIView(context: Context) -> BridgeView {
        let view = BridgeView(strings: strings)
        view.isUserInteractionEnabled = false
        view.style = style
        return view
    }

    func updateUIView(_ view: BridgeView, context: Context) {
        view.style = style
        view.strings = strings
    }

    static func dismantleUIView(_ view: BridgeView, coordinator: ()) { view.detach() }

    final class BridgeView: UIView {
        var strings: StadeTexts { didSet { if cover != nil, strings.language != oldValue.language { uncover(); follow() } } }
        var style = UIUserInterfaceStyle.unspecified {
            didSet {
                host?.overrideUserInterfaceStyle = style
                cover?.overrideUserInterfaceStyle = style
            }
        }
        private weak var host: UIWindow?
        private var registration: (any UITraitChangeRegistration)?
        private var cover: UIWindow?

        init(strings: StadeTexts) {
            self.strings = strings
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, window !== host else { return }
            detach()
            host = window
            window.overrideUserInterfaceStyle = style
            registration = window.registerForTraitChanges([UITraitSceneCaptureState.self]) { [weak self] (_: UIWindow, _: UITraitCollection) in
                self?.follow()
            }
            follow()
        }

        private func follow() {
            guard let host, host.traitCollection.sceneCaptureState == .active, let scene = host.windowScene else { return uncover() }
            guard cover == nil else { return }
            let cover = UIWindow(windowScene: scene)
            cover.windowLevel = .alert + 1
            cover.overrideUserInterfaceStyle = style
            cover.rootViewController = UIHostingController(rootView: CaptureCover().modifier(TextEnvironment(strings: strings)))
            for open in scene.windows { open.endEditing(true) }
            cover.accessibilityViewIsModal = true
            cover.isHidden = false
            cover.layoutIfNeeded()
            self.cover = cover
        }

        func detach() {
            if let registration { host?.unregisterForTraitChanges(registration) }
            registration = nil
            host = nil
            uncover()
        }

        private func uncover() {
            cover?.isHidden = true
            cover?.rootViewController = nil
            cover = nil
        }
    }
}

private struct CaptureCover: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette

    var body: some View {
        ZStack {
            StadePrivacyCover(mark: .stade)
            Text(strings(.screenCaptured))
                .typography(.bodyMedium)
                .foregroundStyle(palette.onBackground.color)
                .padding(.top, 180)
                .padding(.horizontal, 32)
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("captureCover")
    }
}
