import PhotosUI
import StadeKit
import StadeUI
import SwiftUI

struct ChatWallpaper: View {
    private static let wideThreshold: CGFloat = 600

    @Environment(\.stadePalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @State private var image: UIImage?
    var picture: Data?
    var tileSize: CGFloat?
    var opacity = 0.10
    var tone: TonePair?

    var body: some View {
        ZStack {
            if let image {
                GeometryReader { area in
                    Image(uiImage: image).resizable().scaledToFill().frame(width: area.size.width, height: area.size.height).clipped()
                }
                if tileSize == nil { scheme == .dark ? Color.black.opacity(0.35) : Color.white.opacity(0.25) }
            } else {
                pattern
            }
        }
        .background((tone ?? palette.surfaceContainerLow).color)
        .task(id: picture) { await decode() }
        .accessibilityHidden(true)
    }

    private var pattern: some View {
        Canvas { context, size in
            var pattern = context.resolve(Image("ChatPattern"))
            pattern.shading = .color(palette.onSurfaceVariant.color.opacity(opacity))
            let tile = tileSize ?? (size.width >= Self.wideThreshold ? 760 : 560)
            for left in stride(from: 0, to: size.width, by: tile) {
                for top in stride(from: 0, to: size.height, by: tile) {
                    context.draw(pattern, in: CGRect(x: left, y: top, width: tile, height: tile))
                }
            }
        }
    }

    private func decode() async {
        guard let picture else { return image = nil }
        let edge = tileSize == nil ? PhotoView.fullEdge : 200
        let decoded = await Task.detached { MessageImage.decoded(picture, maximumEdge: edge).map { UIImage(cgImage: $0) } }.value
        if !Task.isCancelled { image = decoded }
    }
}

private struct WallpaperPicker: ViewModifier {
    private struct Draft: Identifiable {
        let id = UUID()
        let contents: Data
    }

    @State private var picked: PhotosPickerItem?
    @State private var draft: Draft?
    @Binding var isPresented: Bool
    let onSave: (Data) -> Void

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $isPresented, selection: $picked, matching: .images)
            .task(id: picked) {
                guard let picked else { return }
                if let contents = try? await picked.loadTransferable(type: Data.self) { draft = Draft(contents: contents) }
                self.picked = nil
            }
            .fullScreenCover(item: $draft) { chosen in
                if let editor = PictureEditor(contents: chosen.contents, onSave: { edited in
                    draft = nil
                    onSave(edited)
                }, onCancel: { draft = nil }) {
                    editor
                } else {
                    Color.clear.onAppear { draft = nil }
                }
            }
    }
}

extension View {
    func wallpaperPicker(isPresented: Binding<Bool>, onSave: @escaping (Data) -> Void) -> some View {
        modifier(WallpaperPicker(isPresented: isPresented, onSave: onSave))
    }
}

struct ChatWallpaperCard: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var picks = false
    let picture: Data?
    let onChange: (Data?) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button { picks = true } label: {
                HStack(spacing: 16) {
                    ChatWallpaper(picture: picture, tileSize: 150, opacity: 0.22)
                        .frame(width: 34, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings(.chatWallpaperTitle)).typography(.titleMedium)
                        Text(strings(picture == nil ? .chatWallpaperOffSubtitle : .chatWallpaperOnSubtitle))
                            .typography(.bodySmall)
                            .foregroundStyle(palette.onSurfaceVariant.color)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if picture == nil { Icon(.chevronRight, size: 24).foregroundStyle(palette.onSurfaceVariant.color) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(StadePressStyle())
            .accessibilityIdentifier("chatWallpaper")
            if picture != nil {
                Button { onChange(nil) } label: {
                    Text(strings(.removeWallpaperAction)).typography(.labelLarge).foregroundStyle(palette.error.color)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(StadePressStyle())
                    .accessibilityIdentifier("removeWallpaper")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 20))
        .wallpaperPicker(isPresented: $picks) { onChange($0) }
    }
}
