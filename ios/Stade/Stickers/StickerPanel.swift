import StadeKit
import StadeUI
import SwiftUI
import UniformTypeIdentifiers

struct StickerPanel: View {
    enum Tab {
        case emoji
        case stickers
    }

    static let importTypes: [UTType] = [.zip, .webP, .png, .jpeg, .gif, UTType(filenameExtension: "wastickers") ?? .zip]

    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @State private var doomedSticker: Sticker?
    @State private var doomedPack: StickerPack?
    let stickers: [Sticker]
    let packs: [StickerPack]
    let onSend: (Sticker) -> Void
    let onCreate: () -> Void
    let onImport: () -> Void
    let onDelete: (Sticker) -> Void
    let onDeletePack: (StickerPack) -> Void
    @State var tab = Tab.emoji

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                title(.emoji, strings(.emojiTabLabel))
                title(.stickers, strings(.stickersTabLabel))
            }
            Divider()
            Group {
                if tab == .emoji {
                    Text(strings(.noCustomEmojiYet)).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color).padding(24)
                } else if stickers.isEmpty {
                    empty
                } else {
                    grid
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.background.color)
        .confirmation(
            strings(.deleteStickerConfirmTitle), message: strings(.deleteStickerConfirmBody), icon: .delete, isPresented: isShown($doomedSticker),
            confirm: strings(.delete), cancel: strings(.cancel)
        ) { [doomedSticker] in if let doomedSticker { onDelete(doomedSticker) } }
        .confirmation(
            strings(.stickerPackDeleteTitle), message: strings(.stickerPackDeleteBody), icon: .delete, isPresented: isShown($doomedPack),
            confirm: strings(.delete), cancel: strings(.cancel)
        ) { [doomedPack] in if let doomedPack { onDeletePack(doomedPack) } }
    }

    private func isShown<Value>(_ item: Binding<Value?>) -> Binding<Bool> {
        Binding { item.wrappedValue != nil } set: { if !$0 { item.wrappedValue = nil } }
    }

    private func title(_ target: Tab, _ text: String) -> some View {
        Button { tab = target } label: {
            Text(text).typography(.titleSmall)
                .foregroundStyle(tab == target ? palette.primary.color : palette.onSurfaceVariant.color)
                .frame(maxWidth: .infinity, minHeight: 48)
                .overlay(alignment: .bottom) { if tab == target { Rectangle().fill(palette.primary.color).frame(height: 2) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityAddTraits(tab == target ? .isSelected : [])
    }

    private var empty: some View {
        ScrollView {
            VStack(spacing: 10) {
                Text(strings(.noStickersYet)).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color)
                Button(action: onCreate) { Label { Text(strings(.createStickerAction)) } icon: { Icon(.add, size: 20) } }.buttonStyle(.action(.tonal))
                Button(action: onImport) { Label { Text(strings(.importStickersAction)) } icon: { Icon(.fileDownload, size: 20) }.frame(minHeight: 44) }
                    .typography(.titleSmall)
                    .tint(palette.primary.color)
                Text(strings(.importStickersHint)).typography(.labelMedium).multilineTextAlignment(.center)
                    .foregroundStyle(palette.onSurfaceVariant.color).padding(.horizontal, 32)
            }
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                tile(.add, strings(.createStickerAction), onCreate)
                tile(.fileDownload, strings(.importStickersAction), onImport)
                ForEach(stickers.filter { $0.packID == nil }) { cell($0) }
                ForEach(packs) { pack in
                    let members = stickers.filter { $0.packID == pack.id }
                    if !members.isEmpty {
                        Section {
                            ForEach(members) { cell($0) }
                        } header: {
                            HStack {
                                Text(pack.title).typography(.titleSmall).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                ChatIconButton(icon: .close, title: strings(.stickerPackDeleteAction), size: 14) { doomedPack = pack }
                            }
                            .foregroundStyle(palette.onSurfaceVariant.color)
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private func tile(_ icon: StadeIcon, _ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 14).stroke(palette.outline.color.opacity(0.6), lineWidth: 1.5)
                .aspectRatio(1, contentMode: .fit)
                .overlay { Icon(icon, size: 24).foregroundStyle(palette.primary.color) }
                .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(title)
    }

    private func cell(_ sticker: Sticker) -> some View {
        AnimatedPictureView(contents: sticker.contents, size: 88, moves: false)
            .aspectRatio(1, contentMode: .fit)
            .contentShape(Rectangle())
            .onLongPressGesture { doomedSticker = sticker }
            .onTapGesture { onSend(sticker) }
            .accessibilityElement()
            .accessibilityLabel(strings(.stickerMessage))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onSend(sticker) }
            .accessibilityAction(named: strings(.delete)) { doomedSticker = sticker }
            .accessibilityIdentifier("sticker")
    }
}

enum StickerFiles {
    static let maximumLength = 64 * 1024 * 1024

    static func read(_ files: [URL]) async -> [(name: String, contents: Data)] {
        await Task.detached(priority: .userInitiated) {
            files.map { file in
                let isScoped = file.startAccessingSecurityScopedResource()
                defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
                let length = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max
                return (file.lastPathComponent, length <= maximumLength ? (try? Data(contentsOf: file)) ?? Data() : Data())
            }
        }.value
    }
}
