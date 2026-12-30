import PhotosUI
import StadeKit
import SwiftUI

@MainActor
protocol SessionAccess: AnyObject {
    func perform<Value: Sendable>(_ operation: @Sendable (StadeSession) async throws -> Value) async -> Value?
    func commit(
        _ operation: @escaping @Sendable (StadeSession) async throws -> Void, then finish: @escaping @MainActor ((any Error)?) -> Void
    ) async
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

struct ReplyTarget: Equatable {
    let id: String
    let author: String
    let content: MessageBody
}

@MainActor
@Observable
final class ConversationTools {
    let room: ChatRoom
    let recorder = VoiceRecorder()
    let player: VoicePlayer
    let search = ChatSearchState()

    var draft = "" { didSet { if draft != oldValue { draftChanged() } } }
    var replyTarget: ReplyTarget?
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
    @ObservationIgnored private let describe: (any Error) -> String
    @ObservationIgnored private var typing: TypingReporter?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var savedDraft: String?
    @ObservationIgnored private var wallpaperStamp: Data?

    init(
        room: ChatRoom, access: any SessionAccess, strings: ChatStrings, player: VoicePlayer, describe: @escaping (any Error) -> String
    ) {
        self.describe = describe
        self.room = room
        self.access = access
        self.strings = strings
        self.player = player
        guard case .contact(let contactID) = room else { return }
        typing = TypingReporter { [weak access] isTyping in
            _ = await access?.attempt { try await $0.reportTyping(isTyping, to: contactID) }
        }
    }

    var canSend: Bool { hasText || !pictures.isEmpty || video != nil || voice != nil }
    private var hasText: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var buttonMode: VoiceSendButton.Mode { recorder.isRecording ? .stop : canSend ? .send : .microphone }

    func open() async {
        guard savedDraft == nil else { return await refresh() }
        let id = room.id
        let restored = await access.perform { try await $0.draft(in: id) }
        savedDraft = restored
        if let restored, draft.isEmpty { draft = restored }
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
        let id = room.id, scope = room.scope
        let shown = wallpaperStamp
        let state = await access.perform { session in
            let stamp = try await session.wallpaperStamp()
            return (
                try await session.scheduledMessages(for: id), try await session.pinnedMessages(in: id),
                Set(try await session.starredReferences().filter { $0.scope == scope && $0.chatID == id }.map(\.messageID)),
                stamp, stamp == shown ? nil : try await session.wallpaper(in: id)
            )
        }
        guard let state else { return }
        (scheduled, pinned, starred) = (state.0, state.1, state.2)
        guard state.3 != shown else { return }
        (wallpaperStamp, wallpaper) = (state.3, state.4)
    }

    func refreshStickers() async {
        guard let loaded = await access.perform({ (try await $0.stickers(), try await $0.stickerPacks()) }) else { return }
        (stickers, packs) = loaded
    }

    func show(_ key: ChatTextKey, _ kind: ChatNotice.Kind) { notice = ChatNotice(text: strings(key), kind: kind) }

    func report(_ event: SessionEvent) {
        guard case .contact(let contactID) = room else { return }
        switch event {
        case .contactConnected(contactID, _): show(.contactConnected, .success)
        case .decryptFailed(contactID): show(.decryptFailed, .error)
        case .handshakeRejected(contactID, let reason):
            notice = ChatNotice(text: strings(.handshakeRejected, strings(reason)), kind: .error)
        default: break
        }
    }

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
        let kept = (draft: draft, pictures: pictures, video: video, voice: voice, reply: replyTarget)
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines), room = room
        var parts = kept.pictures.enumerated().map { ChatPart.picture($1, caption: $0 == 0 ? text : "") }
        if let video { parts.append(.video(video, caption: parts.isEmpty ? text : "")) }
        if parts.isEmpty, !text.isEmpty { parts.append(.text(text)) }
        if let voice { parts.append(.voice(voice)) }
        let sent = parts
        player.stop()
        showsStickers = false
        (draft, pictures, video, voice, replyTarget) = ("", [], nil, nil, nil)
        await access.commit { try await $0.send(sent, to: room, replyingTo: kept.reply?.id, clearingDraft: true) } then: { [self] failure in
            guard let failure else { return savedDraft = "" }
            draft = draft.isEmpty ? kept.draft : kept.draft + "\n" + draft
            pictures = kept.pictures + pictures
            video = video ?? kept.video
            voice = voice ?? kept.voice
            replyTarget = replyTarget ?? kept.reply
            notice = ChatNotice(text: strings(.sendFailed, describe(failure)), kind: .error)
        }
    }

    func canSchedule() -> Bool {
        if !hasText { show(.scheduleTextOnly, .info) }
        return hasText
    }

    func schedule(at time: Int64) async {
        let id = room.id, reply = replyTarget?.id, text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard time > Int64(Date.now.timeIntervalSince1970 * 1000) else { return show(.scheduleTimeInPast, .error) }
        await access.commit { try await $0.schedule(text, to: id, at: time, replyingTo: reply, clearingDraft: true) } then: { [self] failure in
            if let failure { return notice = ChatNotice(text: strings(.sendFailed, describe(failure)), kind: .error) }
            (savedDraft, draft, replyTarget) = ("", "", nil)
            notice = ChatNotice(text: strings(.messageScheduled, ChatClock.scheduled(time)), kind: .success)
        }
        await refresh()
    }

    func cancelScheduled(_ message: ScheduledMessage) async {
        _ = await access.attempt { try await $0.cancelScheduled(message.id) }
        await refresh()
    }

    func send(_ sticker: Sticker) async {
        let room = room
        await access.commit { try await $0.send([.sticker(sticker)], to: room) } then: { [self] failure in
            if failure != nil { show(.stickerCreationFailed, .error) }
        }
    }

    func addsWithoutEditing(_ contents: Data) async -> Bool {
        guard contents.starts(with: Data("GIF8".utf8)) else { return false }
        if contents.count > Attachment.maximumBytes { show(.stickerGifTooLarge, .error) } else { await addSticker(contents) }
        return true
    }

    func keep(_ sticker: MessageBody) async {
        let isKept = await access.attempt { try await $0.keepSticker(from: sticker) }
        show(isKept ? .stickerSavedToPack : .stickerCreationFailed, isKept ? .success : .error)
        await refreshStickers()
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

    func pin(_ messageIDs: Set<String>) async {
        let id = room.id, isPinned = !messageIDs.isSubset(of: pinned)
        _ = await access.attempt { session in
            for message in messageIDs { try await session.setPinned(isPinned, message: message, in: id) }
        }
        await refresh()
    }

    func star(_ messageIDs: Set<String>) async {
        let id = room.id, scope = room.scope, isStarred = !messageIDs.isSubset(of: starred)
        _ = await access.attempt { session in
            for message in messageIDs { try await session.setStarred(isStarred, message: message, scope: scope, in: id) }
        }
        await refresh()
    }

    func delete(_ messageIDs: Set<String>) async {
        let room = room
        _ = await access.attempt { try await $0.delete(messageIDs, in: room) }
        await refresh()
    }

    func find(_ query: String, _ filter: SearchFilter) async -> [String] {
        let id = room.id, scope = room.scope
        return await access.perform { try await $0.search(query, filter: filter, scope: scope, in: id) } ?? []
    }

    func setWallpaper(_ contents: Data?) async {
        let id = room.id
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

    func takeUnsavedDraft() -> (room: String, text: String)? {
        guard let savedDraft, savedDraft != draft else { return nil }
        self.savedDraft = draft
        return (room.id, draft)
    }

    private func persistDraft() async {
        guard let savedDraft, savedDraft != draft else { return }
        let id = room.id, text = draft
        if await access.attempt({ try await $0.saveDraft(text, in: id) }) { self.savedDraft = text }
    }
}
