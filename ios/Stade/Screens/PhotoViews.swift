import StadeKit
import StadeUI
import SwiftUI

struct PhotoView: View {
    static let bubbleEdge = 900
    static let fullEdge = 2400

    @Environment(AppModel.self) private var model
    @State private var image: UIImage?
    @State private var failed = false
    let message: ChatMessage
    let maximumEdge: Int

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Label(model.strings(failed ? .photoUnreadable : .messagePhoto), systemImage: "photo")
                    .frame(minWidth: 160, minHeight: 120)
            }
        }
        .task(id: message.id) {
            let content = message.content, edge = maximumEdge
            image = await Task.detached {
                content.imageData.flatMap { MessageImage.decoded($0, maximumEdge: edge) }.map { UIImage(cgImage: $0) }
            }.value
            failed = image == nil
        }
    }
}

struct PhotoScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.stadePalette) private var palette
    @State private var scale = 1.0
    @GestureState private var pinch = 1.0
    let message: ChatMessage

    var body: some View {
        NavigationStack {
            PhotoView(message: message, maximumEdge: PhotoView.fullEdge)
                .scaleEffect(min(max(scale * pinch, 1), 5))
                .gesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { scale = min(max(scale * $0.magnification, 1), 5) })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background.color)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.strings.body(of: message.content))
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier("photo")
                .safeAreaInset(edge: .bottom) {
                    if !message.content.caption.isEmpty { Text(message.content.caption).padding(16).accessibilityHidden(true) }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(model.strings(.close)) { dismiss() }.accessibilityIdentifier("closePhoto")
                    }
                }
        }
    }
}

struct PhotoDraft: View {
    @Environment(AppModel.self) private var model
    let image: MessageImage
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let picture = UIImage(data: image.data) {
                Image(uiImage: picture).resizable().scaledToFill()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: StadeRadius.medium))
                    .accessibilityHidden(true)
            }
            Text(model.strings(.photoPreviewBody)).font(StadeFont.bodySmall).quiet()
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("photoDraft")
            Button(action: onRemove) { Image(systemName: "xmark").frame(width: 44, height: 44) }
                .accessibilityLabel(model.strings(.photoRemove))
                .accessibilityIdentifier("removePhoto")
        }
    }
}
