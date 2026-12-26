import StadeKit
import StadeUI
import SwiftUI

@main
struct StadeApp: App {
    @UIApplicationDelegateAdaptor(PlatformAppDelegate.self) private var platform
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: AppModel

    init() {
        UIView.appearance(whenContainedInInstancesOf: [UIDocumentPickerViewController.self]).tintColor = .systemBlue
        let model = AppModel(onion: OnionTransport(directory: .applicationSupportDirectory.appending(path: "Stade/tor", directoryHint: .isDirectory)), notifier: .shared)
        _model = State(initialValue: model)
        model.shield.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .modifier(SystemLinks())
                .modifier(TextEnvironment(strings: model.strings))
                .environment(model)
                .background(WindowBridge(style: model.theme.style) { model.recordActivity() })
                .onOpenURL { model.open($0) }
                .task { await model.start() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: model.enterBackground()
            case .active:
                model.enterForeground()
                model.notifier?.becameActive()
            default: break
            }
        }
    }
}
