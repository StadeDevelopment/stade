import StadeKit
import StadeUI
import SwiftUI

struct PhotoView: View {
    static let bubbleEdge = 900
    static let fullEdge = 2400

    @Environment(AppModel.self) private var model
    @State private var image: UIImage?
    @State private var failed = false
    let content: MessageBody
    let maximumEdge: Int

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Label { Text(model.strings(failed ? .photoUnreadable : .messagePhoto)) } icon: { Icon(.image, size: 24) }
                    .frame(minWidth: 160, minHeight: 120)
            }
        }
        .task(id: content) {
            let content = content, edge = maximumEdge
            image = await Task.detached {
                content.imageData.flatMap { MessageImage.decoded($0, maximumEdge: edge) }.map { UIImage(cgImage: $0) }
            }.value
            failed = image == nil
        }
    }
}

struct PhotoScreen: View {
    @Environment(AppModel.self) private var model
    let content: MessageBody

    var body: some View {
        PhotoViewer(label: model.strings.body(of: content), caption: content.caption) {
            PhotoView(content: content, maximumEdge: PhotoView.fullEdge)
        } actions: { EmptyView() }
    }
}

struct PhotoViewer<Picture: View, Actions: View>: View {
    private static var maximumScale: CGFloat { 5 }
    private static var doubleTapScale: CGFloat { 2.5 }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var offset = CGSize.zero
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag = CGSize.zero
    let label: String
    var caption = ""
    @ViewBuilder let picture: Picture
    @ViewBuilder let actions: Actions

    var body: some View {
        GeometryReader { area in
            picture
                .foregroundStyle(.white)
                .scaleEffect(limited(scale * pinch))
                .offset(bounded(CGSize(width: offset.width + drag.width, height: offset.height + drag.height), in: area.size))
                .frame(width: area.size.width, height: area.size.height)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { withAnimation(.easeOut(duration: 0.2)) { toggleZoom() } }
                .onTapGesture { if scale <= 1.01 { dismiss() } }
                .gesture(
                    DragGesture()
                        .updating($drag) { value, state, _ in if scale > 1 { state = value.translation } }
                        .onEnded { value in
                            guard scale > 1 else { return }
                            offset = bounded(
                                CGSize(width: offset.width + value.translation.width, height: offset.height + value.translation.height), in: area.size
                            )
                        }
                )
                .simultaneousGesture(
                    MagnifyGesture()
                        .updating($pinch) { value, state, _ in state = value.magnification }
                        .onEnded { value in
                            scale = limited(scale * value.magnification)
                            offset = bounded(offset, in: area.size)
                        }
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier("photo")
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 4) {
                actions
                Button { dismiss() } label: { Icon(.close, size: 24).frame(width: 48, height: 48).contentShape(Rectangle()) }
                    .buttonStyle(StadePressStyle())
                    .accessibilityLabel(model.strings(.close))
                    .accessibilityIdentifier("closePhoto")
            }
            .foregroundStyle(.white)
            .padding(8)
        }
        .overlay(alignment: .bottom) {
            if !caption.isEmpty { Text(caption).typography(.bodyMedium).foregroundStyle(.white).padding(16).accessibilityHidden(true) }
        }
        .background(.black.opacity(0.94), ignoresSafeAreaEdges: .all)
        .presentationBackground(.clear)
        .accessibilityAction(.escape) { dismiss() }
    }

    private func limited(_ scale: CGFloat) -> CGFloat { min(max(scale, 1), Self.maximumScale) }

    private func bounded(_ offset: CGSize, in area: CGSize) -> CGSize {
        let width = area.width * (scale - 1) / 2, height = area.height * (scale - 1) / 2
        return CGSize(width: min(max(offset.width, -width), width), height: min(max(offset.height, -height), height))
    }

    private func toggleZoom() {
        offset = .zero
        scale = scale > 1.01 ? 1 : Self.doubleTapScale
    }
}

struct PhotoDraft: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let image: MessageImage
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let picture = UIImage(data: image.data) {
                Image(uiImage: picture)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                    .overlay(alignment: .topTrailing) { remove }
            }
            Text(model.strings(.photoPreviewBody))
                .typography(.labelSmall)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("photoDraft")
        }
    }

    private var remove: some View {
        Button(action: onRemove) {
            Icon(.close, size: 14)
                .foregroundStyle(palette.onErrorContainer.color)
                .frame(width: 20, height: 20)
                .background(palette.errorContainer.color, in: Circle())
                .padding(4)
                .frame(width: 44, height: 44, alignment: .topTrailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(model.strings(.photoRemove))
        .accessibilityIdentifier("removePhoto")
    }
}
