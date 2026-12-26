import SwiftUI
import UIKit

struct WindowBridge: UIViewRepresentable {
    let style: UIUserInterfaceStyle
    let onActivity: @MainActor () -> Void

    func makeCoordinator() -> TouchObserver { TouchObserver(onActivity) }

    func makeUIView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.isUserInteractionEnabled = false
        view.observer = context.coordinator
        view.style = style
        return view
    }

    func updateUIView(_ view: BridgeView, context: Context) {
        view.style = style
    }

    final class BridgeView: UIView {
        weak var observer: TouchObserver?
        var style = UIUserInterfaceStyle.unspecified {
            didSet { window?.overrideUserInterfaceStyle = style }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, let observer else { return }
            window.overrideUserInterfaceStyle = style
            observer.attach(to: window)
        }
    }

    @MainActor
    final class TouchObserver: NSObject, UIGestureRecognizerDelegate {
        private let onActivity: @MainActor () -> Void
        private var recognizer: UITapGestureRecognizer?

        init(_ onActivity: @escaping @MainActor () -> Void) {
            self.onActivity = onActivity
            super.init()
            for name in [UITextField.textDidChangeNotification, UITextView.textDidChangeNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(textChanged), name: name, object: nil)
            }
        }

        func attach(to window: UIWindow) {
            guard recognizer?.view !== window else { return }
            recognizer?.view?.removeGestureRecognizer(recognizer!)
            let recognizer = UITapGestureRecognizer()
            recognizer.cancelsTouchesInView = false
            recognizer.delegate = self
            window.addGestureRecognizer(recognizer)
            self.recognizer = recognizer
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            onActivity()
            return false
        }

        @objc private func textChanged() { onActivity() }
    }
}
