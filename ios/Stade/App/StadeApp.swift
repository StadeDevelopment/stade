import StadeKit
import StadeUI
import SwiftUI

@main
struct StadeApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: AppModel

    init() {
        UIView.appearance(whenContainedInInstancesOf: [UIDocumentPickerViewController.self]).tintColor = .systemBlue
        let model = AppModel(onion: OnionTransport(directory: .applicationSupportDirectory.appending(path: "Stade/tor", directoryHint: .isDirectory)))
        _model = State(initialValue: model)
        model.shield.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(\.chatStrings, ChatStrings(model.language))
                .environment(\.locale, model.strings.locale)
                .environment(\.layoutDirection, model.strings.isRightToLeft ? .rightToLeft : .leftToRight)
                .background(WindowBridge(style: model.theme.style) { model.recordActivity() })
                .onOpenURL { model.open($0) }
                .task { await model.start() }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: model.enterBackground()
            case .active: model.enterForeground()
            default: break
            }
        }
    }
}
