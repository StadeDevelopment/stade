import PhotosUI
import StadeKit
import StadeUI
import SwiftUI

struct ChatComposer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var draft = ""
    @State private var error: MessageFailure?
    @State private var picked: PhotosPickerItem?
    @State private var photo: MessageImage?
    @State private var photoFailed = false
    @FocusState private var isWriting: Bool
    let contactID: String
    let nickname: String
    @Binding var replyTarget: ChatMessage?
    let onSent: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let replyTarget { replyBanner(replyTarget).padding(.horizontal, 12).padding(.top, 8) }
            if let problem { ErrorText(text: problem).padding(.horizontal, 20).padding(.top, 8) }
            if let photo { PhotoDraft(image: photo) { self.photo = nil }.padding(.horizontal, 12).padding(.top, 8) }
            HStack(alignment: .bottom, spacing: 8) {
                field
                sendButton
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .background(palette.surface.color, ignoresSafeAreaEdges: .bottom)
        .task(id: picked) { await preparePhoto() }
        .onChange(of: replyTarget?.id) { _, target in if target != nil { isWriting = true } }
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 0) {
            TextField("", text: $draft, prompt: Text(model.strings(.messagePlaceholder)).foregroundStyle(palette.onSurfaceVariant.color), axis: .vertical)
                .typography(.bodyLarge)
                .lineLimit(1...5)
                .focused($isWriting)
                .padding(.vertical, 16)
                .padding(.leading, 18)
                .accessibilityLabel(model.strings(.messagePlaceholder))
                .accessibilityIdentifier("composer")
            PhotosPicker(selection: $picked, matching: .images) {
                AttachmentIcon()
            }
            .buttonStyle(StadePressStyle())
            .accessibilityLabel(model.strings(.photoChoose))
            .accessibilityIdentifier("choosePhoto")
        }
        .frame(minHeight: 54)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 27))
        .overlay { RoundedRectangle(cornerRadius: 27).strokeBorder(isWriting ? palette.primary.color : .clear, lineWidth: 1.5) }
        .animation(.easeOut(duration: 0.22), value: isWriting)
    }

    private var sendButton: some View {
        Button(action: send) {
            Image(systemName: "paperplane.fill")
                .icon(24)
                .foregroundStyle(canSend ? palette.onPrimary.color : palette.onSurfaceVariant.color)
                .frame(width: 54, height: 54)
                .background(canSend ? palette.primary.color : palette.surfaceContainerHigh.color, in: Circle())
        }
        .buttonStyle(StadePressStyle())
        .disabled(!canSend)
        .accessibilityLabel(model.strings(.send))
        .accessibilityIdentifier("send")
    }

    private var problem: String? {
        if photoFailed { return model.strings(.photoUnreadable) }
        guard let error, error != .empty else { return nil }
        return model.strings(error == .tooLong ? .messageTooLong : error == .reserved ? .messageReserved : .operationFailed)
    }

    private func replyBanner(_ target: ChatMessage) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.strings(.replyingTo, target.isOutgoing ? model.strings(.you) : nickname))
                    .typography(.labelMedium)
                    .foregroundStyle(palette.primary.color)
                Text(model.strings.body(of: target.content))
                    .typography(.bodySmall)
                    .foregroundStyle(palette.onSurfaceVariant.color)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("replyBanner")
            Button { replyTarget = nil } label: {
                Image(systemName: "xmark").icon(24).foregroundStyle(palette.onSurfaceVariant.color).frame(width: 48, height: 48)
            }
            .buttonStyle(StadePressStyle())
            .accessibilityLabel(model.strings(.cancelReply))
            .accessibilityIdentifier("cancelReply")
        }
    }

    private var canSend: Bool { photo != nil || !draft.allSatisfy(\.isWhitespace) }

    private func preparePhoto() async {
        guard let picked else { return }
        photoFailed = false
        let contents = try? await picked.loadTransferable(type: Data.self)
        let prepared = await Task.detached { contents.flatMap { try? MessageImage(preparing: $0) } }.value
        guard !Task.isCancelled else { return }
        photo = prepared
        photoFailed = prepared == nil
        self.picked = nil
    }

    private func send() {
        let text = draft, target = replyTarget, image = photo
        draft = ""
        replyTarget = nil
        photo = nil
        Task {
            error = await model.send(text, with: image, to: contactID, replyingTo: target?.id)
            if error != nil, draft.isEmpty, photo == nil { (draft, replyTarget, photo) = (text, target, image) }
            await onSent()
        }
    }
}

private struct AttachmentIcon: View {
    @Environment(\.stadePalette) private var palette

    var body: some View {
        Image(systemName: "paperclip")
            .icon(24)
            .foregroundStyle(palette.primary.color)
            .frame(width: 48, height: 54)
            .contentShape(Rectangle())
    }
}
