import StadeKit
import StadeUI
import SwiftUI

struct StickerMaker: View {
    @Environment(\.chatStrings) private var strings
    @State private var contents: Data
    @State private var picture: UIImage?
    @State private var isBusy = false
    let onSave: (Data) -> Void
    let onCancel: () -> Void

    init(contents: Data, onSave: @escaping (Data) -> Void, onCancel: @escaping () -> Void) {
        _contents = State(initialValue: contents)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                ChatIconButton(symbol: "xmark", title: strings(.cancel), action: onCancel)
                Text(strings(.stickerMakerTitle)).font(StadeFont.titleMedium).frame(maxWidth: .infinity)
                ChatIconButton(symbol: "checkmark", title: strings(.saveStickerAction)) {
                    isBusy = true
                    onSave(contents)
                }
                .disabled(isBusy || picture == nil)
                .accessibilityIdentifier("saveSticker")
            }
            .padding(6)
            Group {
                if let picture { Image(uiImage: picture).resizable().scaledToFit().accessibilityHidden(true) } else { ProgressView().tint(.white) }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 24) {
                ChatIconButton(symbol: "rotate.left", title: strings(.rotateLeftAction), size: 22) { rotate(times: 3) }
                ChatIconButton(symbol: "rotate.right", title: strings(.rotateRightAction), size: 22) { rotate(times: 1) }
            }
            .disabled(isBusy)
            .padding(12)
        }
        .foregroundStyle(.white)
        .background(Color.black.ignoresSafeArea())
        .task(id: contents) {
            let contents = contents
            picture = await Task.detached { MessageImage.decoded(contents, maximumEdge: 1280).map { UIImage(cgImage: $0) } }.value
        }
    }

    private func rotate(times: Int) {
        isBusy = true
        let current = contents
        Task {
            contents = await Task.detached {
                (try? (0..<times).reduce(current) { turned, _ in try PictureEditing.rotated(turned) }) ?? current
            }.value
            isBusy = false
        }
    }
}

struct StickerDetails: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    let contents: Data?
    let timestamp: Int64
    let canSave: Bool
    let onSave: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            if let contents { AnimatedPictureView(contents: contents).frame(width: 140, height: 140) }
            Text(ChatClock.exact(timestamp)).font(StadeFont.body).foregroundStyle(palette.onSurfaceVariant.color)
            if canSave {
                Button(action: onSave) {
                    Label(strings(.saveStickerToPackAction), systemImage: "arrow.down.to.line").frame(maxWidth: .infinity)
                }
                .buttonStyle(ChatCapsuleButtonStyle())
            }
            Button(strings(.closeAction), action: onClose).font(StadeFont.titleSmall).frame(minHeight: 44).tint(palette.primary.color)
        }
        .padding(24)
        .presentationDetents([.height(340)])
        .accessibilityIdentifier("stickerDetails")
    }
}

struct StickerImportSummary: ViewModifier {
    @Environment(\.chatStrings) private var strings
    @Binding var result: StickerImportResult?

    func body(content: Content) -> some View {
        content.alert(
            result.map { $0.added > 0 ? strings(.stickersImported, $0.added) : strings(.stickersImportedNone) } ?? "",
            isPresented: Binding { result != nil } set: { if !$0 { result = nil } }, presenting: result
        ) { _ in
            Button(strings(.understood), role: .cancel) {}
        } message: { Text(details($0)) }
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
