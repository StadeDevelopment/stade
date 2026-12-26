import Photos
import StadeKit
import StadeUI
import SwiftUI
import UniformTypeIdentifiers

enum PictureExport {
    static func save(_ contents: Data) async -> ChatTextKey {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { return .imageSaveFailed }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: contents, options: nil)
            }
            return .imageSaved
        } catch {
            return .imageSaveFailed
        }
    }

    @MainActor static func copy(_ contents: Data) -> ChatTextKey {
        guard let source = CGImageSourceCreateWithData(contents as CFData, nil), let type = CGImageSourceGetType(source) as String? else {
            return .imageCopyFailed
        }
        UIPasteboard.general.setItems([[type: contents]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        return .imageCopied
    }
}

struct PictureViewer: View {
    private static let doubleTapScale = 2.5
    private static let maximumScale = 5.0

    @Environment(\.chatStrings) private var strings
    @State private var scale = 1.0
    @State private var offset = CGSize.zero
    @State private var isShown = false
    @State private var note: ChatTextKey?
    @GestureState private var pinch = 1.0
    @GestureState private var pan = CGSize.zero
    let contents: Data
    let picture: UIImage
    let onClose: () -> Void

    var body: some View {
        GeometryReader { space in
            let shown = min(max(scale * pinch, 1), Self.maximumScale)
            Image(uiImage: picture).resizable().scaledToFit()
                .frame(width: space.size.width, height: space.size.height)
                .scaleEffect(shown * (isShown ? 1 : 0.9))
                .offset(bounded(CGSize(width: offset.width + pan.width, height: offset.height + pan.height), shown, space.size))
                .contentShape(Rectangle())
                .gesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }.onEnded { value in
                    scale = min(max(scale * value.magnification, 1), Self.maximumScale)
                    offset = bounded(offset, scale, space.size)
                })
                .simultaneousGesture(DragGesture().updating($pan) { value, state, _ in if scale > 1 { state = value.translation } }.onEnded { value in
                    guard scale > 1 else { return }
                    offset = bounded(
                        CGSize(width: offset.width + value.translation.width, height: offset.height + value.translation.height), scale, space.size
                    )
                })
                .onTapGesture(count: 2) { location in
                    withAnimation(.easeOut(duration: 0.2)) {
                        if scale > 1.01 {
                            scale = 1
                            offset = .zero
                        } else {
                            scale = Self.doubleTapScale
                            offset = bounded(CGSize(
                                width: (space.size.width / 2 - location.x) * (scale - 1), height: (space.size.height / 2 - location.y) * (scale - 1)
                            ), scale, space.size)
                        }
                    }
                }
                .onTapGesture { if scale <= 1.01 { close() } }
                .accessibilityLabel(strings(.photoMessage))
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier("photo")
        }
        .opacity(isShown ? 1 : 0)
        .background(Color.black.opacity(isShown ? 0.94 : 0).ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 4) {
                ChatIconButton(symbol: "arrow.down.to.line", title: strings(.saveImageAction)) { Task { note = await PictureExport.save(contents) } }
                ChatIconButton(symbol: "doc.on.doc", title: strings(.copyImageAction)) { note = PictureExport.copy(contents) }
                ChatIconButton(symbol: "xmark", title: strings(.closePhoto), action: close).accessibilityIdentifier("closePhoto")
            }
            .foregroundStyle(.white)
            .padding(8)
        }
        .overlay(alignment: .bottom) {
            if let note {
                Text(strings(note)).typography(.bodyMedium).foregroundStyle(.white).padding(12)
                    .background(.black.opacity(0.7), in: Capsule()).padding(24)
                    .task(id: note) {
                        try? await Task.sleep(for: .milliseconds(3500))
                        self.note = nil
                    }
            }
        }
        .presentationBackground(.clear)
        .onAppear { withAnimation(.easeOut(duration: 0.22)) { isShown = true } }
    }

    private func bounded(_ value: CGSize, _ scale: Double, _ space: CGSize) -> CGSize {
        let fit = min(space.width / picture.size.width, space.height / picture.size.height)
        let across = max(0, (picture.size.width * fit * scale - space.width) / 2), down = max(0, (picture.size.height * fit * scale - space.height) / 2)
        return CGSize(width: min(max(value.width, -across), across), height: min(max(value.height, -down), down))
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.16)) { isShown = false } completion: { onClose() }
    }
}
