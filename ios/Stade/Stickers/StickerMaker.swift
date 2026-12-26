import StadeKit
import StadeUI
import SwiftUI

struct StickerMaker: View {
    @Environment(\.chatStrings) private var strings
    @State private var contents: Data?
    @State private var hasFailed = false
    @State private var picture: UIImage?
    @State private var isBusy = false
    let onSave: (Data) -> Void
    let onCancel: () -> Void

    private let original: Data

    init(contents: Data, onSave: @escaping (Data) -> Void, onCancel: @escaping () -> Void) {
        original = contents
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                ChatIconButton(symbol: "xmark", title: strings(.cancel), action: onCancel)
                Text(strings(.stickerMakerTitle)).typography(.titleMedium).frame(maxWidth: .infinity)
                ChatIconButton(symbol: "checkmark", title: strings(.saveStickerAction)) {
                    guard let contents else { return }
                    isBusy = true
                    onSave(contents)
                }
                .disabled(isBusy || picture == nil)
                .accessibilityIdentifier("saveSticker")
            }
            .padding(6)
            Group {
                if let picture {
                    Image(uiImage: picture).resizable().scaledToFit().accessibilityHidden(true)
                } else if hasFailed {
                    Text(strings(.stickerCreationFailed)).typography(.bodyMedium)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 24) {
                ChatIconButton(symbol: "rotate.left", title: strings(.rotateLeftAction), size: 22) { rotate(times: 3) }
                ChatIconButton(symbol: "rotate.right", title: strings(.rotateRightAction), size: 22) { rotate(times: 1) }
            }
            .disabled(isBusy || contents == nil)
            .padding(12)
        }
        .foregroundStyle(.white)
        .background(Color.black.ignoresSafeArea())
        .task {
            let original = original
            show(await Task.detached { try? PictureEditing.reduced(original) }.value)
            hasFailed = contents == nil
        }
    }

    private func rotate(times: Int) {
        guard let current = contents else { return }
        isBusy = true
        Task {
            show(await Task.detached {
                (try? (0..<times).reduce(current) { turned, _ in try PictureEditing.rotated(turned) }) ?? current
            }.value)
            isBusy = false
        }
    }

    private func show(_ made: Data?) {
        contents = made
        picture = made.flatMap(UIImage.init(data:))
    }
}

struct StickerDetails: View {
    @Environment(\.chatStrings) private var strings
    let contents: Data?
    let timestamp: Int64
    let canSave: Bool
    let onSave: () -> Void
    let onClose: () -> Void

    var body: some View {
        DialogCard {
            if let contents { AnimatedPictureView(contents: contents, size: 140).frame(width: 140, height: 140) }
            Text(ChatClock.exact(timestamp)).typography(.bodyMedium)
            if canSave { Button(strings(.saveStickerToPackAction), action: onSave).buttonStyle(.action(.tonal, fills: true)) }
            Button(strings(.closeAction), action: onClose).buttonStyle(.action(.text)).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .accessibilityIdentifier("stickerDetails")
    }
}

struct StickerImportSummary: ViewModifier {
    @Environment(\.chatStrings) private var strings
    @Binding var result: StickerImportResult?

    func body(content: Content) -> some View {
        content.dialog(isPresented: Binding { result != nil } set: { if !$0 { result = nil } }) {
            if let result {
                MessageDialog(title: result.added > 0 ? strings(.stickersImported, result.added) : strings(.stickersImportedNone)) {
                    Text(details(result))
                } actions: {
                    Button(strings(.understood)) { self.result = nil }.buttonStyle(.action(.text))
                }
            }
        }
    }

    private func details(_ result: StickerImportResult) -> String {
        var lines = result.packs.isEmpty ? [] : [result.packs.joined(separator: ", ")]
        if result.duplicates > 0 { lines.append(strings(.stickersImportDuplicates, result.duplicates)) }
        if result.unreadable > 0 { lines.append(strings(.stickersImportUnreadable, result.unreadable)) }
        return lines.joined(separator: "\n")
    }
}

extension View {
    func stickerImportSummary(_ result: Binding<StickerImportResult?>) -> some View { modifier(StickerImportSummary(result: result)) }
}
