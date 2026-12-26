import PhotosUI
import StadeKit
import SwiftUI

@MainActor
protocol SessionAccess: AnyObject {
    func perform<Value: Sendable>(_ operation: @Sendable (StadeSession) async throws -> Value) async -> Value?
}

extension AppModel: SessionAccess {}

extension SessionAccess {
    func attempt(_ operation: @escaping @Sendable (StadeSession) async throws -> Void) async -> Bool {
        await perform { session in
            do {
                try await operation(session)
                return true
            } catch {
                return false
            }
        } ?? false
    }

    func deliverScheduledMessages() async {
        while !Task.isCancelled {
            _ = await attempt { try await $0.sendDueMessages() }
            try? await Task.sleep(for: StadeSession.scheduleInterval)
        }
    }
}

@MainActor
@Observable
final class ConversationTools {
    let contactID: String
    let recorder = VoiceRecorder()
    let player: VoicePlayer
    let search = ChatSearchState()

    var draft = "" { didSet { if draft != oldValue { draftChanged() } } }
    var replyTarget: ChatMessage?
    var pictures = [MessageImage]()
    var video: MessageVideo?
    var voice: VoiceNote?
    var notice: ChatNotice?
    var showsStickers = false
    var importResult: StickerImportResult?
    private(set) var isPreparing = false
    private(set) var stickers = [Sticker]()
    private(set) var packs = [StickerPack]()
    private(set) var scheduled = [ScheduledMessage]()
    private(set) var pinned = [String]()
    private(set) var starred = Set<String>()
    private(set) var wallpaper: Data?

    @ObservationIgnored private let access: any SessionAccess
    @ObservationIgnored private let strings: ChatStrings
    @ObservationIgnored private let describe: (MessageFailure) -> String
    @ObservationIgnored private var typing: TypingReporter?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var savedDraft: String?

    init(
        contactID: String, access: any SessionAccess, strings: ChatStrings, player: VoicePlayer, describe: @escaping (MessageFailure) -> String
    ) {
        self.describe = describe
        self.contactID = contactID
        self.access = access
        self.strings = strings
        self.player = player
        typing = TypingReporter { [weak access] isTyping in
            _ = await access?.attempt { try await $0.reportTyping(isTyping, to: contactID) }
        }
    }

    var canSend: Bool { hasText || !pictures.isEmpty || video != nil || voice != nil }
    private var hasText: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var buttonMode: VoiceSendButton.Mode { recorder.isRecording ? .stop : canSend ? .send : .microphone }

    func open() async {
        guard savedDraft == nil else { return await refresh() }
        let id = contactID
        let restored = await access.perform { try await $0.draft(in: id) }
        savedDraft = restored
        if let restored, draft.isEmpty { draft = restored }
        wallpaper = await access.perform { try await $0.wallpaper(in: id) } ?? nil
        await refresh()
        await refreshStickers()
    }

    func leave() async {
        recorder.cancel()
        player.stop()
        typing?.stop()
        saving?.cancel()
        await persistDraft()
    }

    func refresh() async {
        let id = contactID
        let state = await access.perform { session in
            (
                try await session.scheduledMessages(for: id), try await session.pinnedMessages(in: id),
                Set(try await session.starredReferences().filter { $0.scope == .direct && $0.chatID == id }.map(\.messageID))
            )
        }
        guard let state else { return }
        (scheduled, pinned, starred) = state
    }

    func refreshStickers() async {
        guard let loaded = await access.perform({ (try await $0.stickers(), try await $0.stickerPacks()) }) else { return }
        (stickers, packs) = loaded
    }

    func show(_ key: ChatTextKey, _ kind: ChatNotice.Kind) { notice = ChatNotice(text: strings(key), kind: kind) }

    func toggleRecording() async {
        if recorder.isRecording { return await finishRecording(reachedLimit: false) }
        guard await VoiceRecorder.requestPermission() else { return show(.voiceRecordingFailed, .error) }
        voice = nil
        player.stop()
        do {
            try recorder.start { [weak self] end in Task { await self?.finishRecording(reachedLimit: end == .limit) } }
        } catch {
            show(.voiceRecordingFailed, .error)
        }
    }

    private func finishRecording(reachedLimit: Bool) async {
        do {
            voice = try await recorder.finish()
            if reachedLimit { show(.voiceMaxDurationReached, .info) }
        } catch {
            show(error as? VoiceFailure == .tooShort ? .voiceTooShort : .voiceCodecUnavailable, .error)
        }
    }

    func attach(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        isPreparing = true
        defer { isPreparing = false }
        let picked = await MediaPicking.load(items)
        pictures += picked.pictures
        if let film = picked.video { video = film }
        if let problem = picked.problems.first { show(problem, .error) }
    }

    func replacePicture(at index: Int, with contents: Data) async {
        guard pictures.indices.contains(index) else { return }
        let edited = await Task.detached { try? MessageImage(preparing: contents) }.value
        guard pictures.indices.contains(index) else { return }
        if let edited { pictures[index] = edited } else { show(.photoTooBig, .error) }
    }

    func send() async {
        guard canSend else { return }
        let id = contactID, reply = replyTarget?.id, pictures = pictures, video = video, voice = voice
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        player.stop()
        (draft, self.pictures, self.video, self.voice, replyTarget) = ("", [], nil, nil, nil)
        if pictures.isEmpty, video == nil, !text.isEmpty {
            let failure = await access.perform { session -> MessageFailure? in
                do {
                    try await session.send(text, to: id, replyingTo: reply)
                    return nil
                } catch {
                    return error as? MessageFailure ?? .unknownContact
                }
            }
            if let failure = failure ?? nil {
                if draft.isEmpty { draft = text }
                notice = ChatNotice(text: strings(.sendFailed, describe(failure)), kind: .error)
            }
        }
        for (index, picture) in pictures.enumerated() {
            let caption = index == 0 ? text : ""
            if await !access.attempt({ try await $0.send(picture, caption: caption, to: id, replyingTo: reply) }) { show(.photoSendFailed, .error) }
        }
        if let video {
            let caption = pictures.isEmpty ? text : ""
            if await !access.attempt({ try await $0.send(video, caption: caption, to: id, replyingTo: reply) }) { show(.videoSendFailed, .error) }
        }
        if let voice, await !access.attempt({ try await $0.send(voice, to: id, replyingTo: reply) }) { show(.voiceSendFailed, .error) }
    }

    func canSchedule() -> Bool {
        if !hasText { show(.scheduleTextOnly, .info) }
        return hasText
    }

    func schedule(at time: Int64) async {
        let id = contactID, reply = replyTarget?.id, text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let isFuture = time > Int64(Date.now.timeIntervalSince1970 * 1000)
        guard isFuture, await access.attempt({ try await $0.schedule(text, to: id, at: time, replyingTo: reply) }) else {
            return show(.scheduleTimeInPast, .error)
        }
        (draft, replyTarget) = ("", nil)
        notice = ChatNotice(text: strings(.messageScheduled, ChatClock.scheduled(time)), kind: .success)
        await refresh()
    }

    func cancelScheduled(_ message: ScheduledMessage) async {
        _ = await access.attempt { try await $0.cancelScheduled(message.id) }
        await refresh()
    }

    func send(_ sticker: Sticker) async {
        let id = contactID
        if await !access.attempt({ try await $0.send(sticker, to: id) }) { show(.stickerCreationFailed, .error) }
    }

    func addsWithoutEditing(_ contents: Data) async -> Bool {
        guard contents.starts(with: Data("GIF8".utf8)) else { return false }
        if contents.count > Attachment.maximumBytes { show(.stickerGifTooLarge, .error) } else { await addSticker(contents) }
        return true
    }

    func addSticker(_ contents: Data) async {
        if await !access.attempt({ try await $0.addSticker(contents) }) { show(.stickerCreationFailed, .error) }
        await refreshStickers()
    }

    func remove(_ sticker: Sticker) async {
        _ = await access.attempt { try await $0.removeSticker(sticker.id) }
        await refreshStickers()
    }

    func remove(_ pack: StickerPack) async {
        _ = await access.attempt { try await $0.removeStickerPack(pack.id) }
        await refreshStickers()
    }

    func importStickers(_ files: [URL]) async {
        let contents = await StickerFiles.read(files)
        importResult = await access.perform { try await $0.importStickers(contents) }
        await refreshStickers()
    }

    func togglePin(_ messageID: String) async {
        let id = contactID, isPinned = !pinned.contains(messageID)
        _ = await access.attempt { try await $0.setPinned(isPinned, message: messageID, in: id) }
        await refresh()
    }

    func star(_ messageIDs: Set<String>) async {
        let id = contactID, isStarred = !messageIDs.isSubset(of: starred)
        _ = await access.attempt { session in
            for message in messageIDs { try await session.setStarred(isStarred, message: message, in: id) }
        }
        await refresh()
    }

    func delete(_ messageIDs: Set<String>) async {
        let id = contactID
        _ = await access.attempt { try await $0.deleteMessages(messageIDs, in: id) }
        await refresh()
    }

    func find(_ query: String, _ filter: SearchFilter) async -> [String] {
        let id = contactID
        return await access.perform { try await $0.search(query, filter: filter, in: id) } ?? []
    }

    func setWallpaper(_ contents: Data?) async {
        let id = contactID
        if await access.attempt({ try await $0.setWallpaper(contents, in: id) }) {
            wallpaper = await access.perform { try await $0.wallpaper(in: id) } ?? nil
        } else {
            show(.photoTooBig, .error)
        }
    }

    private func draftChanged() {
        guard savedDraft != nil else { return }
        typing?.changed(draft)
        saving?.cancel()
        saving = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            await self?.persistDraft()
        }
    }

    private func persistDraft() async {
        guard let savedDraft, savedDraft != draft else { return }
        let id = contactID, text = draft
        if await access.attempt({ try await $0.saveDraft(text, in: id) }) { self.savedDraft = text }
    }
}
