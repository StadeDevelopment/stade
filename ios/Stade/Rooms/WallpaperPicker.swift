import PhotosUI
import StadeKit
import SwiftUI

private struct WallpaperPicker: ViewModifier {
    private struct Draft: Identifiable {
        let id = UUID()
        let contents: Data
    }

    @State private var picked: PhotosPickerItem?
    @State private var draft: Draft?
    @Binding var isPresented: Bool
    let tools: ConversationTools?

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $isPresented, selection: $picked, matching: .images)
            .onChange(of: picked) {
                guard let item = picked else { return }
                picked = nil
                Task {
                    if let contents = try? await item.loadTransferable(type: Data.self) { draft = Draft(contents: contents) }
                }
            }
            .fullScreenCover(item: $draft) { chosen in
                if let editor = PictureEditor(contents: chosen.contents, onSave: { contents in
                    draft = nil
                    Task { await tools?.setWallpaper(contents) }
                }, onCancel: { draft = nil }) {
                    editor
                } else {
                    Color.clear.onAppear { draft = nil }
                }
            }
    }
}

extension View {
    func wallpaperPicker(isPresented: Binding<Bool>, for tools: ConversationTools?) -> some View {
        modifier(WallpaperPicker(isPresented: isPresented, tools: tools))
    }
}
