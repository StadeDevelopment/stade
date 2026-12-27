import Foundation
import StadeCrypto
import StadeKit
import Testing
import UIKit
@testable import Stade

@MainActor
@Suite("Chat safety", .serialized)
struct ChatSafetyTests {
    private let pins = SyntheticPins()

    private func ready() async throws -> (model: AppModel, contact: String) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
        let model = AppModel(
            directory: { directory }, deviceSecret: MemoryDeviceSecret(), biometrics: MemoryBiometricVault(),
            defaults: UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!
        )
        await model.open()
        await model.create(pin: pins.current, nickname: "Synthetic")
        _ = await model.accept(try Invitation.create(owner: .generate(nickname: "Mira", createdAt: 0), addresses: []), alias: "")
        return (model, try #require(model.snapshot.chats.first?.id))
    }

    private func picture(_ color: UIColor) throws -> MessageImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 64, height: 48)
        return try MessageImage(preparing: UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        })
    }

    private func voice() throws -> VoiceNote {
        try VoiceNote(recording: (0..<OpusVoice.sampleRate * 2).map { Int16(9000 * sin(Double($0) * 0.05)) })
    }

    private func locked(_ model: AppModel) async {
        model.lockNow()
        await model.unlock(pin: pins.current)
        #expect(model.stage == .unlocked)
    }

    @Test func everyPartOfOneSendSurvivesALock() async throws {
        let (model, contact) = try await ready()
        let tools = model.tools(for: .contact(contact))
        await tools.open()
        tools.draft = "Caption"
        tools.pictures = [try picture(.red), try picture(.blue), try picture(.green)]
        tools.voice = try voice()
        let sending = Task { await tools.send() }
        while tools.canSend { await Task.yield() }
        await locked(model)
        await sending.value
        let sent = await model.perform { try await $0.messages(with: contact) } ?? []
        #expect(sent.map(\.content.kind) == [.image, .image, .image, .voice])
        #expect(sent.first?.content.caption == "Caption")
        #expect(await model.perform { try await $0.draft(in: contact) } == "")
        await model.wipe()
    }

    @Test func aFailedSendGivesEveryPartBack() async throws {
        let (model, _) = try await ready()
        let tools = model.tools(for: .contact("unknown"))
        await tools.open()
        let reply = ReplyTarget(id: "message", author: "Mira", content: MessageBody("Hello"))
        tools.draft = "Caption"
        tools.pictures = [try picture(.red), try picture(.blue)]
        tools.voice = try voice()
        tools.replyTarget = reply
        let sending = Task { await tools.send() }
        while tools.canSend, tools.notice == nil { await Task.yield() }
        tools.draft = "Typed meanwhile"
        await sending.value
        #expect(tools.pictures.count == 2)
        #expect(tools.voice != nil)
        #expect(tools.replyTarget == reply)
        #expect(tools.draft.contains("Caption") && tools.draft.contains("Typed meanwhile"))
        #expect(tools.notice?.kind == .error)
        await model.wipe()
    }

    @Test func aSentDraftDoesNotReturnAfterALock() async throws {
        let (model, contact) = try await ready()
        let tools = model.tools(for: .contact(contact))
        await tools.open()
        await model.perform { try await $0.saveDraft("Hello", in: contact) }
        tools.draft = "Hello"
        await tools.send()
        await locked(model)
        #expect(await model.perform { try await $0.draft(in: contact) } == "")
        #expect(await model.perform { try await $0.messages(with: contact).count } == 1)
        await model.wipe()
    }

    @Test func aScheduledDraftDoesNotReturnAfterALock() async throws {
        let (model, contact) = try await ready()
        let tools = model.tools(for: .contact(contact))
        await tools.open()
        await model.perform { try await $0.saveDraft("Later", in: contact) }
        tools.draft = "Later"
        await tools.schedule(at: Int64(Date.now.timeIntervalSince1970 * 1000) + 3_600_000)
        await locked(model)
        #expect(await model.perform { try await $0.draft(in: contact) } == "")
        #expect(await model.perform { try await $0.scheduledMessages(for: contact).count } == 1)
        await model.wipe()
    }

    @Test func anUnfinishedDraftIsSavedBeforeTheLock() async throws {
        let (model, contact) = try await ready()
        let tools = model.tools(for: .contact(contact))
        await tools.open()
        tools.draft = "Unfinished"
        await locked(model)
        #expect(await model.perform { try await $0.draft(in: contact) } == "Unfinished")
        await model.wipe()
    }

    @Test func aFailedScheduleNamesItsReason() async throws {
        let (model, contact) = try await ready()
        let tools = model.tools(for: .contact(contact)), texts = ChatStrings(model.language)
        await tools.open()
        let later = Int64(Date.now.timeIntervalSince1970 * 1000) + 3_600_000
        tools.draft = String(repeating: "x", count: 4_000_000)
        await tools.schedule(at: later)
        #expect(tools.notice?.text == texts(.sendFailed, texts(.messageTooLong)))
        tools.draft = "Hello"
        await tools.schedule(at: 1000)
        #expect(tools.notice?.text == texts(.scheduleTimeInPast))
        #expect(tools.draft == "Hello")
        await model.wipe()
    }

    @Test func aChangedWallpaperIsShownInAnOpenChat() async throws {
        let (model, contact) = try await ready()
        let tools = model.tools(for: .contact(contact)), contents = try picture(.red).data
        await tools.open()
        #expect(tools.wallpaper == nil)
        await model.perform { try await $0.setWallpaper(contents, in: contact) }
        await tools.refresh()
        #expect(tools.wallpaper != nil)
        await model.perform { try await $0.setWallpaper(nil, in: contact) }
        await tools.refresh()
        #expect(tools.wallpaper == nil)
        await model.wipe()
    }

    @Test func onlyRealTextIsCopied() async throws {
        let (model, _) = try await ready()
        #expect(model.copyableText(MessageBody("Hello")) == "Hello")
        #expect(model.copyableText(MessageBody("STADE_VID_V1:AAAA\nfilm")) == "film")
        for body in ["STADE_VID_V1:AAAA", "STADE_VOI_V1:AAAA", "STADE_STK_V1:AAAA", "STADE_IMG_V1:AAAA", "STADE_MEM_V1:AAAA"] {
            #expect(model.copyableText(MessageBody(body)) == nil)
        }
        await model.wipe()
    }

    @Test func sendingClosesTheStickerPanel() async throws {
        let (model, contact) = try await ready()
        let tools = model.tools(for: .contact(contact))
        await tools.open()
        tools.showsStickers = true
        tools.draft = "Hello"
        await tools.send()
        #expect(!tools.showsStickers)
        await model.wipe()
    }
}

@MainActor
@Suite("Chat pieces")
struct ChatPieceTests {
    @Test func aFailedEditNeverReturnsTheOriginal() async {
        let stroke = PictureStroke(points: [CGPoint(x: 0.5, y: 0.5)], color: 0xff0000)
        #expect(await PictureEditor.edited(Data("not a picture".utf8), crop: .full, strokes: [stroke]) == nil)
    }

    @Test func everyColourHasAName() {
        #expect(PictureEditor.swatches.map(\.color) == [0xff0000, 0xffc107, 0x2196f3, 0x4caf50, 0xffffff, 0x000000])
        let names = PictureEditor.swatches.map { ChatStrings(.turkish)($0.name) }
        #expect(names == ["Kırmızı", "Sarı", "Mavi", "Yeşil", "Beyaz", "Siyah"])
    }

    @Test func everyLinkIsOfferedOnce() {
        let text = "www.example.com http://a.onion/x www.example.com javascript:alert(1)"
        #expect(MessageBubble.links(in: MessageBody(text)).map(\.url) == ["https://www.example.com", "http://a.onion/x"])
        #expect(MessageBubble.links(in: MessageBody("STADE_IMG_V1:AAAA\nwww.example.com")).isEmpty)
    }

    @Test func theCurrentResultStaysMarkedWhileSearching() {
        let search = ChatSearchState()
        search.open()
        search.show(["a", "b"])
        #expect(search.marks("a") && !search.marks("b"))
        search.step(forward: true)
        #expect(search.marks("b") && !search.marks("a"))
        search.close()
        #expect(!search.marks("b"))
    }
}

@MainActor
@Suite("Chat connection notices", .serialized)
struct ChatConnectionNoticeTests {
    @Test func anOpenChatReportsItsOwnContactEvents() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
        let model = AppModel(
            directory: { directory }, deviceSecret: MemoryDeviceSecret(), biometrics: MemoryBiometricVault(),
            defaults: UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!
        )
        await model.open()
        await model.create(pin: SyntheticPins().current, nickname: "Synthetic")
        let chat = model.tools(for: .contact("contact")), group = model.tools(for: .group("contact")), texts = ChatStrings(model.language)
        await model.announce(.decryptFailed(id: "other"))
        await model.announce(.groupMessage(id: "contact"))
        #expect(chat.notice == nil)
        await model.announce(.decryptFailed(id: "contact"))
        #expect(chat.notice?.text == texts(.decryptFailed) && chat.notice?.kind == .error)
        await model.announce(.contactConnected(id: "contact", isNew: false))
        #expect(chat.notice?.text == texts(.contactConnected) && chat.notice?.kind == .success)
        await model.announce(.handshakeRejected(id: "contact", reason: .hsSignaturesInvalid))
        #expect(chat.notice?.text == texts(.handshakeRejected, texts(.hsSignaturesInvalid)) && chat.notice?.kind == .error)
        #expect(group.notice == nil)
        await model.wipe()
    }
}
