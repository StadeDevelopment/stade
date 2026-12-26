import PhotosUI
import StadeKit
import StadeUI
import SwiftUI

struct ConversationComposer: View {
    private struct EditedPicture: Identifiable {
        let id: Int
        let contents: Data
    }

    private struct StickerDraft: Identifiable {
        let id = UUID()
        let contents: Data
    }

    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @State private var picked = [PhotosPickerItem]()
    @State private var pickedSticker: PhotosPickerItem?
    @State private var picksMedia = false
    @State private var picksSticker = false
    @State private var picksFiles = false
    @State private var schedules = false
    @State private var listsScheduled = false
    @State private var editing: EditedPicture?
    @State private var stickerDraft: StickerDraft?
    @State private var cancelProgress = 0.0
    @FocusState private var isWriting: Bool
    @Bindable var tools: ConversationTools
    let onSent: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if !tools.scheduled.isEmpty { ScheduledMessagesBanner(count: tools.scheduled.count) { listsScheduled = true } }
            VStack(alignment: .leading, spacing: 8) {
                if let target = tools.replyTarget { reply(target) }
                if !tools.pictures.isEmpty {
                    PendingPicturesStrip(pictures: tools.pictures) {
                        editing = EditedPicture(id: $0, contents: tools.pictures[$0].data)
                    } onRemove: { tools.pictures.remove(at: $0) }
                }
                if tools.video != nil { PendingVideoRow { tools.video = nil } }
                if let voice = tools.voice { PendingVoiceRow(note: voice, player: tools.player) { tools.voice = nil } }
                HStack(alignment: .bottom, spacing: 8) {
                    if tools.recorder.isRecording {
                        RecordingStrip(elapsed: tools.recorder.elapsed, cancelProgress: cancelProgress) { tools.recorder.cancel() }
                    } else {
                        field
                    }
                    VoiceSendButton(
                        mode: tools.buttonMode, cancelProgress: $cancelProgress, onTap: tap,
                        onSchedule: tools.room.isContact ? { if tools.canSchedule() { schedules = true } } : nil,
                        onCancel: { tools.recorder.cancel() }
                    )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            if tools.showsStickers { panel.frame(height: 300) }
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .bottom)
        .onChange(of: isWriting) { if isWriting { tools.showsStickers = false } }
        .onChange(of: tools.replyTarget?.id) { if tools.replyTarget != nil { isWriting = true } }
        .onChange(of: tools.scheduled.isEmpty) { if tools.scheduled.isEmpty { listsScheduled = false } }
        .photosPicker(isPresented: $picksMedia, selection: $picked, matching: .any(of: [.images, .videos]))
        .onChange(of: picked) {
            guard !picked.isEmpty else { return }
            let items = picked
            picked = []
            Task { await tools.attach(items) }
        }
        .photosPicker(isPresented: $picksSticker, selection: $pickedSticker, matching: .images)
        .onChange(of: pickedSticker) {
            guard let item = pickedSticker else { return }
            pickedSticker = nil
            Task {
                guard let contents = try? await item.loadTransferable(type: Data.self) else { return tools.show(.stickerCreationFailed, .error) }
                if await !tools.addsWithoutEditing(contents) { stickerDraft = StickerDraft(contents: contents) }
            }
        }
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: StickerPanel.importTypes, allowsMultipleSelection: true) { result in
            guard case let .success(files) = result, !files.isEmpty else { return }
            Task { await tools.importStickers(files) }
        }
        .fullScreenCover(item: $editing) { picture in
            if let editor = PictureEditor(contents: picture.contents, onSave: { contents in
                editing = nil
                Task { await tools.replacePicture(at: picture.id, with: contents) }
            }, onCancel: { editing = nil }) {
                editor
            } else {
                Color.clear.onAppear { editing = nil }
            }
        }
        .fullScreenCover(item: $stickerDraft) { draft in
            StickerMaker(contents: draft.contents) { contents in
                stickerDraft = nil
                Task { await tools.addSticker(contents) }
            } onCancel: { stickerDraft = nil }
        }
        .dialog(isPresented: $schedules) {
            ScheduleMessageDialog { schedules = false } onConfirm: { time in
                schedules = false
                Task { await tools.schedule(at: time) }
            }
        }
        .sheet(isPresented: $listsScheduled) {
            ScheduledMessagesSheet(messages: tools.scheduled) { message in Task { await tools.cancelScheduled(message) } }
        }
        .stickerImportSummary($tools.importResult)
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 0) {
            ChatIconButton(
                icon: tools.showsStickers ? .keyboard : .insertEmoticon,
                title: strings(tools.showsStickers ? .showKeyboardAction : .emojiPickerAction), size: 24
            ) {
                tools.showsStickers.toggle()
                isWriting = !tools.showsStickers
            }
            .frame(height: 54)
            .accessibilityIdentifier("openStickers")
            TextField("", text: $tools.draft, prompt: Text(strings(.typeMessagePlaceholder)).foregroundStyle(palette.onSurfaceVariant.color), axis: .vertical)
                .typography(.bodyLarge)
                .lineLimit(1...5)
                .focused($isWriting)
                .padding(.vertical, 16)
                .accessibilityLabel(strings(.typeMessagePlaceholder))
                .accessibilityIdentifier("composer")
            Group {
                if tools.isPreparing {
                    ProgressView().frame(width: 44, height: 44)
                } else {
                    ChatIconButton(icon: .attachFile, title: strings(.attachPhoto), size: 24) { picksMedia = true }
                }
            }
            .frame(height: 54)
            .accessibilityIdentifier("choosePhoto")
        }
        .foregroundStyle(palette.primary.color)
        .padding(.horizontal, 5)
        .frame(minHeight: 54)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 27))
        .overlay { RoundedRectangle(cornerRadius: 27).strokeBorder(isWriting ? palette.primary.color : .clear, lineWidth: 1.5) }
        .animation(.easeOut(duration: 0.22), value: isWriting)
    }

    private var panel: some View {
        StickerPanel(stickers: tools.stickers, packs: tools.packs) { sticker in
            Task {
                await tools.send(sticker)
                onSent()
            }
        } onCreate: {
            tools.showsStickers = false
            picksSticker = true
        } onImport: { picksFiles = true } onDelete: { sticker in
            Task { await tools.remove(sticker) }
        } onDeletePack: { pack in Task { await tools.remove(pack) } }
    }

    private func reply(_ target: ReplyTarget) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(strings(.replyingToLabel, target.author)).typography(.labelMedium)
                    .foregroundStyle(palette.primary.color)
                Text(ChatText.preview(of: target.content, labels: strings.labels)).typography(.bodySmall).lineLimit(1)
                    .foregroundStyle(palette.onSurfaceVariant.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ChatIconButton(icon: .close, title: strings(.cancelReply)) { tools.replyTarget = nil }
                .foregroundStyle(palette.onSurfaceVariant.color)
                .accessibilityIdentifier("cancelReply")
        }
        .accessibilityIdentifier("replyBanner")
    }

    private func tap() {
        Task {
            guard tools.buttonMode == .send else { return await tools.toggleRecording() }
            await tools.send()
            onSent()
        }
    }
}
