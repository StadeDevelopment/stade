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
    var onReady: (Bool) -> Void = { _ in }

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
            onReady(!failed)
        }
    }
}

struct PhotoScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.chatStrings) private var strings
    @State private var note: ChatNotice?
    let content: MessageBody

    var body: some View {
        PhotoViewer(label: model.strings.body(of: content), caption: content.caption) {
            PhotoView(content: content, maximumEdge: PhotoView.fullEdge)
        } actions: {
            ChatIconButton(icon: .fileDownload, title: strings(.saveImageAction), size: 24) { export(or: .imageSaveFailed) { await PictureExport.save($0) } }
                .accessibilityIdentifier("savePhoto")
            ChatIconButton(icon: .contentCopy, title: strings(.copyImageAction), size: 24) { export(or: .imageCopyFailed) { PictureExport.copy($0) } }
                .accessibilityIdentifier("copyPhoto")
        }
        .chatNotice($note)
    }

    private func export(or failure: ChatTextKey, _ action: @escaping @MainActor (Data) async -> ChatTextKey) {
        Task {
            let content = content
            let contents = await Task.detached { content.imageData }.value
            let outcome = if let contents { await action(contents) } else { failure }
            note = ChatNotice(text: strings(outcome), kind: [.imageSaved, .imageCopied].contains(outcome) ? .success : .error)
        }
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

struct PortraitScreen: View {
    @State private var image: UIImage?
    let name: String
    let picture: Data

    var body: some View {
        PhotoViewer(label: name) {
            if let image { Image(uiImage: image).resizable().scaledToFit() } else { Color.clear }
        } actions: { EmptyView() }
            .task {
                let picture = picture, edge = PhotoView.fullEdge
                image = await Task.detached { MessageImage.decoded(picture, maximumEdge: edge).map { UIImage(cgImage: $0) } }.value
            }
    }
}
