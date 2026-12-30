import StadeKit
import StadeUI
import SwiftUI

struct TextEnvironment: ViewModifier {
    let strings: StadeTexts

    func body(content: Content) -> some View { content.appLocale(strings.language) }
}

struct SystemLinks: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var imported: StickerImportResult?
    @State private var refuses = false
    private let inbox = SharedInbox.shared

    func body(content: Content) -> some View {
        content
            .onChange(of: model.notifier?.openRequest) { model.openNotifiedChat() }
            .onChange(of: model.stage, initial: true) { _, stage in
                guard stage == .unlocked else { return }
                model.openNotifiedChat()
                takeStickers()
            }
            .onChange(of: inbox.stickers.count) { takeStickers() }
            .onChange(of: inbox.refusals) { refuses = true }
            .stickerImportSummary($imported)
            .information(
                model.strings(.importStickersAction), message: model.strings(.stickersImportedNone), isPresented: $refuses,
                close: model.strings(.understood)
            )
    }

    private func takeStickers() {
        guard model.isUnlocked, !inbox.stickers.isEmpty else { return }
        Task { imported = await model.importSharedStickers() }
    }
}
