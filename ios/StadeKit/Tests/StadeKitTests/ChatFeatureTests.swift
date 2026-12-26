import CoreGraphics
import Foundation
import Testing
@testable import StadeKit

@Suite("Chat features")
struct ChatFeatureTests {
    private func sticker(_ red: Double = 1) -> Data {
        Picture.encoded(Picture.make(width: 64, height: 64, color: CGColor(srgbRed: red, green: 0.2, blue: 0, alpha: 1)), as: .png)
    }

    private func lone() async throws -> (device: TestDevice, contact: String) {
        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { bob.remove() }
        return (alice, try await alice.session.accept(bob.session.invitation(), alias: "").contactID)
    }

    @Test func voiceStickersAndVideoArriveUnchanged() async throws {
        let pair = try await LinkedPair()
        let voice = try VoiceNote(recording: Speech.samples(20_000))
        let film = try await Film.make(codec: .h264, type: .mp4, seconds: 1)
        defer { try? FileManager.default.removeItem(at: film) }
        let video = try await MessageVideo(preparing: film)
        try await pair.alice.session.addSticker(sticker())
        let chosen = try #require(try await pair.alice.session.stickers().first)
        try await pair.alice.session.send(voice, to: pair.bobID)
        try await pair.alice.session.send(video, caption: " film ", to: pair.bobID)
        try await pair.alice.session.send(chosen, to: pair.bobID, replyingTo: pair.alice.session.messages(with: pair.bobID)[0].id)
        try await pair.settled()
        let received = try await pair.bob.session.messages(with: pair.aliceID).map(\.content)
        #expect(received.map(\.kind) == [.voice, .video, .sticker])
        #expect(received[0].voice == voice)
        #expect(received[1].attachment == video.data && received[1].caption == "film")
        #expect(received[2].attachment == chosen.contents && received[2].replyTo != nil)
        await pair.close()
    }

    @Test func theLargestAttachmentFitsBeforeAndAfterASession() async throws {
        let pair = try await LinkedPair()
        let largest = Data((0..<Attachment.maximumBytes).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try await pair.alice.session.deliver(Attachment.sticker(largest), to: pair.bobID, replyingTo: nil)
        try await pair.settled()
        #expect(try await pair.bob.session.messages(with: pair.aliceID).first?.content.attachment == largest)
        await pair.close()

        let alice = try await TestDevice("Alice"), bob = try await TestDevice("Bob")
        defer { alice.remove(); bob.remove() }
        let bobID = try await alice.session.accept(bob.session.invitation(), alias: "").contactID
        let aliceID = try await bob.session.accept(alice.session.invitation(), alias: "").contactID
        let limit = String(repeating: "x", count: StadeSession.waitingLimit)
        try await alice.session.startVanishing(in: bobID, for: VanishDuration.options[0])
        try await alice.session.deliver(limit, to: bobID, replyingTo: nil)
        await #expect(throws: MessageFailure.tooLong) { try await alice.session.deliver(limit + "x", to: bobID, replyingTo: nil) }
        let wires = LoopbackConnection.pair()
        let tasks = [
            Task { try await alice.session.serve(wires.0, outbound: true) }, Task { try await bob.session.serve(wires.1, outbound: false) }
        ]
        #expect(try await eventually { try await bob.session.messages(with: aliceID).first?.body.utf8.count == limit.utf8.count })
        await wires.0.close()
        for task in tasks { _ = await task.result }
    }

    @Test func typingIsShownUntilItStopsAndCanBeTurnedOff() async throws {
        let pair = try await LinkedPair()
        func isTyping() async throws -> Bool { try await pair.bob.session.chatAttributes()[pair.aliceID]?.isTyping == true }
        try await pair.alice.session.reportTyping(true, to: pair.bobID)
        #expect(try await eventually { try await isTyping() })
        try await pair.alice.session.reportTyping(false, to: pair.bobID)
        #expect(try await eventually { try await !isTyping() })
        try await pair.alice.session.reportTyping(true, to: pair.bobID)
        #expect(try await eventually { try await isTyping() })
        try await pair.alice.session.send("done", to: pair.bobID)
        #expect(try await eventually { try await !isTyping() })
        try await pair.settled()
        let count = pair.wires.0.sent.count
        try await pair.alice.session.setSendsTyping(false)
        try await pair.alice.session.reportTyping(true, to: pair.bobID)
        #expect(pair.wires.0.sent.count == count)
        #expect(try await pair.alice.session.messages(with: pair.bobID).count == 1)
        #expect(try await pair.bob.session.snapshot().unread == 1)
        await pair.close()
    }

    @Test func profilesAndAvatarsReachOldAndNewContacts() async throws {
        let pair = try await LinkedPair()
        try await pair.alice.session.setProfile(status: .dnd, bio: "  çok\nmeşgul ")
        try await pair.alice.session.setAvatar(picture: sticker())
        try await pair.settled()
        let seen = try #require(try await pair.bob.session.chatAttributes()[pair.aliceID])
        #expect(seen.status == "dnd" && seen.bio == "çokmeşgul" && seen.everConnected)
        #expect(seen.avatar == (try await pair.alice.session.preferences().avatar))
        #expect(seen.avatar.map(StickerFormat.isJPEG) == true)
        #expect(try await pair.bob.session.messages(with: pair.aliceID).isEmpty)

        let carol = try await TestDevice("Carol")
        let aliceID = try await carol.session.accept(pair.alice.session.invitation(), alias: "").contactID
        _ = try await pair.alice.session.accept(carol.session.invitation(), alias: "")
        let wires = LoopbackConnection.pair()
        let alice = pair.alice.session
        let tasks = [Task { try await alice.serve(wires.0, outbound: true) }, Task { try await carol.session.serve(wires.1, outbound: false) }]
        #expect(try await eventually { try await carol.session.chatAttributes()[aliceID]?.avatar == seen.avatar })
        #expect(try await eventually { try await carol.session.chatAttributes()[aliceID]?.bio == "çokmeşgul" })
        await wires.0.close()
        for task in tasks { _ = await task.result }
        carol.remove()

        try await pair.alice.session.setAvatar(picture: nil)
        try await pair.settled()
        #expect(try await pair.bob.session.chatAttributes()[pair.aliceID]?.avatar == nil)
        await pair.close()
    }

    @Test func draftsPinsAndArchiveAreKept() async throws {
        let (device, contact) = try await lone()
        defer { device.remove() }
        let session = device.session
        try await session.saveDraft("yarım 🧅", in: contact)
        try await session.setPinned(true, chat: contact)
        try await session.setArchived(true, chat: contact)
        #expect(try await session.isQuietlyArchived(contact))
        try await session.setUnarchivesOnMessage(true)
        #expect(try await !session.isQuietlyArchived(contact))
        await session.lock()
        #expect(try await session.unlock(pin: SyntheticPin.current) == .success)
        let kept = try #require(try await session.chatAttributes()[contact])
        #expect(kept.draft == "yarım 🧅" && kept.pinnedAt != nil && kept.isArchived)
        try await session.saveDraft(String(repeating: "x", count: 20_001), in: contact)
        #expect(try await session.draft(in: contact).count == 20_000)
        try await session.saveDraft(" \n", in: contact)
        #expect(try await session.draft(in: contact).isEmpty)
        try await session.setPinned(false, chat: contact)
        try await session.setArchived(false, chat: contact)
        #expect(try await session.chatAttributes()[contact] == nil)
    }

    @Test func anArchivedChatReturnsOnlyWhenAsked() async throws {
        let pair = try await LinkedPair()
        try await pair.bob.session.setArchived(true, chat: pair.aliceID)
        try await pair.alice.session.send("one", to: pair.bobID)
        try await pair.settled()
        #expect(try await pair.bob.session.chatAttributes()[pair.aliceID]?.isArchived == true)
        try await pair.bob.session.setUnarchivesOnMessage(true)
        try await pair.alice.session.send("two", to: pair.bobID)
        try await pair.settled()
        #expect(try await pair.bob.session.chatAttributes()[pair.aliceID]?.isArchived == false)
        await pair.close()
    }

    @Test func anArchivedRoomReturnsOnlyWhenAsked() async throws {
        let circle = try await Circle(["Alice", "Bob"])
        try await circle.befriend(0, 1)
        let group = try await circle.group(0, [1]), stadium = try await circle[0].createStadium(named: "Saha")
        try await circle[0].invite([circle.ids[1]], toStadium: stadium, addresses: [syntheticOnion])
        #expect(try await eventually { try await circle[1].stadium(stadium) != nil })
        let rooms = [group, stadium]
        for room in rooms { try await circle[1].setArchived(true, chat: room) }
        for (text, staysArchived) in [("one", true), ("two", false)] {
            try await circle[1].setUnarchivesOnMessage(!staysArchived)
            try await circle[0].send(text, toGroup: group)
            try await circle[0].post(text, toStadium: stadium)
            #expect(try await eventually { try await circle.texts(1, group).last == text })
            #expect(try await eventually { try await circle.posts(1, stadium).last == text })
            let attributes = try await circle[1].chatAttributes()
            for room in rooms { #expect((attributes[room]?.isArchived == true) == staysArchived) }
        }
        await circle.finish()
    }

    @Test func pinnedChatsComeFirst() {
        func chat(_ id: String, _ time: Int64, unread: Int = 0) -> ChatSummary {
            ChatSummary(
                id: id, nickname: id, isVerified: false, hasSession: true, isConnected: false, unread: unread, preview: nil, lastActivity: time,
                signingKey: Data()
            )
        }
        var pinned = ChatAttributes(), older = ChatAttributes()
        pinned.pinnedAt = 9
        older.pinnedAt = 5
        older.isArchived = true
        let attributes = ["b": older, "c": pinned]
        let chats = [chat("a", 30), chat("b", 10, unread: 2), chat("c", 1), chat("d", 40, unread: 1)]
        #expect(ChatOrder.sorted(chats, by: attributes).map(\.id) == ["c", "b", "d", "a"])
        #expect(ChatOrder.archivedUnread(chats, by: attributes) == 1)
    }

    @Test func starsPinsAndDeletionStayTogether() async throws {
        let (device, contact) = try await lone()
        defer { device.remove() }
        let session = device.session
        for text in ["one", "two", "three"] {
            try await session.send(text, to: contact)
            device.clock.advance(seconds: 1)
        }
        let ids = try await session.messages(with: contact).map(\.id)
        for id in ids {
            try await session.setStarred(true, message: id, in: contact)
            try await session.setPinned(true, message: id, in: contact)
            device.clock.advance(seconds: 1)
        }
        #expect(try await session.starredMessages().map(\.message.body) == ["three", "two", "one"])
        #expect(try await session.pinnedMessages(in: contact) == ids.reversed())
        try await session.setPinned(false, message: ids[0], in: contact)
        try await session.deleteMessages([ids[1], ids[2]], in: contact)
        #expect(try await session.messages(with: contact).map(\.body) == ["one"])
        #expect(try await session.pinnedMessages(in: contact).isEmpty)
        #expect(try await session.starredReferences().map(\.messageID) == [ids[0]])
        try await session.unstarAll()
        #expect(try await session.starredMessages().isEmpty)
    }

    @Test func aDeletedMessageIsNeverSent() async throws {
        let pair = try await LinkedPair()
        await pair.wires.0.close()
        for task in pair.tasks { _ = await task.result }
        try await pair.alice.session.send("regret", to: pair.bobID)
        let id = try await pair.alice.session.messages(with: pair.bobID)[0].id
        #expect(try await pair.alice.session.pendingRecords(with: pair.bobID) == 1)
        try await pair.alice.session.deleteMessages([id], in: pair.bobID)
        #expect(try await pair.alice.session.pendingRecords(with: pair.bobID) == 0)
        await pair.close()
    }

    @Test func searchFindsTextButNeverEncodedMedia() async throws {
        let (device, contact) = try await lone()
        defer { device.remove() }
        let session = device.session
        try await session.send("Merhaba DÜNYA 100%", to: contact)
        device.clock.advance(seconds: 1)
        let first = try await session.messages(with: contact)[0].id
        try await session.addSticker(sticker())
        let image = try await session.stickers()[0]
        try await session.send(image, to: contact)
        try await session.send(image, to: contact, replyingTo: first)
        try await session.send("merhaba again", to: contact, replyingTo: first)
        try await session.send(try VoiceNote(recording: Speech.samples(16_000)), to: contact)
        #expect(try await session.search("MERHABA", in: contact).count == 2)
        #expect(try await session.search("merhaba", in: contact).last == first)
        for text in ["iVBOR", "STADE", first, "_", "  "] { #expect(try await session.search(text, in: contact).isEmpty, "\(text)") }
        #expect(try await session.search("%", in: contact) == [first])
        #expect(try await session.search("", filter: .stickers, in: contact).count == 2)
        #expect(try await session.search("", filter: .voice, in: contact).count == 1)
        #expect(try await session.search("", filter: .media, in: contact).isEmpty)
        #expect(try await session.searchEverywhere("dünya").map(\.message.id) == [first])
    }

    @Test(arguments: [
        ("Sahilde", "SAHİLDE", true), ("ışık", "IŞIK", true), ("KIŞ", "kiş", true), ("Straße", "STRASSE", false), ("Ölçü", "öLÇÜ", true),
        ("Привет", "ПРИВЕТ", true), ("a😀b", "😀B", true), ("kısa", "daha uzun", false), ("metin", "", true)
    ])
    func searchFoldsLettersLikeTheOriginal(text: String, query: String, isFound: Bool) {
        #expect(KotlinText.contains(text, query) == isFound)
    }

    @Test func roomsAreSearchedAndStarredToo() async throws {
        let (device, contact) = try await lone()
        defer { device.remove() }
        let session = device.session
        try await session.send("Merhaba kişi", to: contact)
        device.clock.advance(seconds: 1)
        let group = try await session.createGroup(named: "Grup")
        try await session.send("merhaba grup", toGroup: group)
        device.clock.advance(seconds: 1)
        let stadium = try await session.createStadium(named: "Saha")
        try await session.post("merhaba saha", toStadium: stadium)
        try await session.addSticker(sticker())
        let image = try await session.stickers()[0]
        try await session.send(.sticker(image.contents), toGroup: group)
        let found = try await session.searchEverywhere(" MERHABA ")
        #expect(found.map(\.scope) == [.stadium, .group, .direct])
        #expect(found.map(\.chatID) == [stadium, group, contact])
        #expect(found.map(\.nickname).prefix(2) == ["Saha", "Grup"])
        #expect(try await session.searchEverywhere("iVBOR").isEmpty)
        #expect(try await session.search("grup", scope: .group, in: group) == [found[1].message.id])
        #expect(try await session.search("", filter: .stickers, scope: .group, in: group).count == 1)
        #expect(try await session.search("SAHA", scope: .stadium, in: stadium) == [found[0].message.id])
        for match in found {
            try await session.setStarred(true, message: match.message.id, scope: match.scope, in: match.chatID)
            device.clock.advance(seconds: 1)
        }
        #expect(try await session.starredMessages().map(\.message.body) == ["Merhaba kişi", "merhaba grup", "merhaba saha"])
        try await session.deleteStadiumMessage(found[0].message.id, inStadium: stadium)
        try await session.leaveGroup(group)
        #expect(try await session.starredMessages().map(\.reference.chatID) == [contact])
    }

    @Test func scheduledMessagesWaitForTheirTime() async throws {
        let (device, contact) = try await lone()
        defer { device.remove() }
        let session = device.session
        let time = device.clock.now
        try await session.schedule(" later ", to: contact, at: time + 60_000)
        try await session.schedule("soon", to: contact, at: time + 1000)
        try await session.schedule("never", to: contact, at: time + 1000)
        await #expect(throws: MessageFailure.reserved) { try await session.schedule("STADE_TYP_V1:1", to: contact, at: time) }
        let waiting = try await session.scheduledMessages(for: contact)
        #expect(waiting.map(\.text) == ["soon", "never", "later"])
        try await session.cancelScheduled(waiting[1].id)
        try await session.sendDueMessages()
        #expect(try await session.messages(with: contact).isEmpty)
        await session.lock()
        #expect(try await session.unlock(pin: SyntheticPin.current) == .success)
        device.clock.advance(seconds: 2)
        try await session.sendDueMessages()
        #expect(try await session.messages(with: contact).map(\.body) == ["soon"])
        device.clock.advance(seconds: 3600)
        try await session.sendDueMessages()
        try await session.sendDueMessages()
        #expect(try await session.messages(with: contact).map(\.body) == ["soon", "later"])
        #expect(try await session.scheduledMessages(for: contact).isEmpty)
    }

    @Test func stickerPacksAreImportedOnce() async throws {
        let (device, _) = try await lone()
        defer { device.remove() }
        let session = device.session
        let gif = Picture.animation(frames: 3, width: 20, height: 20)
        let archive = StoredArchive.make([
            ("title", Data("Kediler".utf8)), ("1.png", sticker(0.1)), ("2.gif", gif), ("3.png", sticker(0.1)), ("bad.png", Data([0x89, 0x50, 0x4e, 0x47, 0, 0, 0, 0]))
        ])
        let result = try await session.importStickers([("p.zip", archive), ("x.png", sticker(0.5)), ("x.txt", Data("no".utf8))])
        #expect(result == StickerImportResult(packs: ["Kediler"], added: 3, duplicates: 1, unreadable: 2))
        let again = try await session.importStickers([("p.zip", archive)])
        #expect(again == StickerImportResult(packs: [], added: 0, duplicates: 3, unreadable: 1))
        let pack = try #require(try await session.stickerPacks().first)
        #expect(try await session.stickers().count { $0.packID == pack.id } == 2)
        #expect(try await session.stickers().contains { $0.contents == gif })
        try await session.removeStickerPack(pack.id)
        #expect(try await session.stickers().map(\.packID) == [nil])
        #expect(try await session.stickerPacks().isEmpty)
        await #expect(throws: MessageImage.Failure.unreadable) { try await session.addSticker(Data("x".utf8)) }
    }

    @Test func linkPreviewsNeedPermissionAndHtml() async throws {
        struct Loader: LinkPreviewLoader {
            let type: String
            func page(at url: URL) async throws -> (contents: Data, contentType: String) {
                (Data("<head><TITLE> Başlık </TITLE><meta property='og:description' content='Açıklama'></head>".utf8), type)
            }
        }
        let (device, _) = try await lone()
        defer { device.remove() }
        let session = device.session
        let html = Loader(type: "text/html; charset=utf-8")
        #expect(try await session.linkPreview(for: "https://a.b", using: html) == nil)
        try await session.setShowsLinkPreviews(true)
        #expect(try await session.linkPreview(for: "https://a.b", using: Loader(type: "image/png")) == nil)
        #expect(try await session.linkPreview(for: "file:///etc/hosts", using: html) == nil)
        let preview = try #require(try await session.linkPreview(for: "https://a.b", using: html))
        #expect(preview.title == "Başlık" && preview.description == "Açıklama")
        #expect(try await session.linkPreview(for: "https://a.b", using: Loader(type: "image/png")) == preview)
        #expect(LinkPreview(url: "x", page: Data("<title></title>".utf8)) == nil)
    }

    @Test func everythingIsBackedUpAndRemovedWithTheContact() async throws {
        let (device, contact) = try await lone()
        let fresh = try await TestDevice()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".stadeios")
        defer { device.remove(); fresh.remove(); try? FileManager.default.removeItem(at: file) }
        let session = device.session
        try await session.send("kept", to: contact)
        let id = try await session.messages(with: contact)[0].id
        try await session.saveDraft("draft", in: contact)
        try await session.setPinned(true, chat: contact)
        try await session.setPinned(true, message: id, in: contact)
        try await session.setStarred(true, message: id, in: contact)
        try await session.schedule("later", to: contact, at: device.clock.now + 5000)
        try await session.setWallpaper(sticker(), in: contact)
        try await session.setProfile(status: .idle, bio: "bio")
        try await session.setAvatar(picture: sticker())
        try await session.setSendsTyping(false)
        _ = try await session.importStickers([("p.zip", StoredArchive.make([("1.png", sticker())]))])
        let passphrase = UUID().uuidString
        #expect(try await session.exportBackup(to: file, passphrase: passphrase, pin: SyntheticPin.current) == .success)
        try await fresh.session.restoreBackup(from: file, passphrase: passphrase, pin: SyntheticPin.replacement)
        #expect(try await fresh.session.chatAttributes() == session.chatAttributes())
        #expect(try await fresh.session.preferences() == session.preferences())
        #expect(try await fresh.session.pinnedMessages(in: contact) == [id])
        #expect(try await fresh.session.starredMessages().map(\.message.body) == ["kept"])
        #expect(try await fresh.session.scheduledMessages(for: contact) == session.scheduledMessages(for: contact))
        #expect(try await fresh.session.wallpaper(in: contact) == session.wallpaper(in: contact))
        #expect(try await fresh.session.stickers() == session.stickers())
        #expect(try await fresh.session.stickerPacks() == session.stickerPacks())

        try await session.removeContact(contact)
        #expect(try await session.chatAttributes().isEmpty)
        #expect(try await session.starredReferences().isEmpty)
        #expect(try await session.scheduledMessages(for: contact).isEmpty)
        #expect(try await session.wallpaper(in: contact) == nil)
        #expect(try await session.stickers().count == 1)
    }

    @Test func aBackupMadeBeforeTheseFeaturesStillOpens() async throws {
        let device = try await TestDevice()
        defer { device.remove() }
        let file = try #require(Bundle.module.url(forResource: "Golden", withExtension: nil)).appendingPathComponent("earlier.stadeios")
        try await device.session.restoreBackup(from: file, passphrase: "synthetic earlier backup", pin: SyntheticPin.current)
        let chat = try #require(try await device.session.snapshot().chats.first)
        #expect(chat.nickname == "Bora")
        #expect(try await device.session.messages(with: chat.id).map(\.body) == ["earlier", "mesaj 🧅"])
        #expect(try await device.session.chatAttributes().isEmpty)
        #expect(try await device.session.preferences() == ChatPreferences())
    }
}

enum StoredArchive {
    static func make(_ entries: [(name: String, contents: Data)]) -> Data {
        var archive = Data()
        for entry in entries {
            let checksum = entry.contents.reduce(UInt32.max) { sum, byte in
                (0..<8).reduce(sum ^ UInt32(byte)) { value, _ in value & 1 == 1 ? value >> 1 ^ 0xedb88320 : value >> 1 }
            } ^ .max
            func little(_ value: Int, _ length: Int) -> Data { Data((0..<length).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
            archive += Data([0x50, 0x4b, 3, 4]) + little(20, 2) + little(0, 8) + little(Int(checksum), 4)
            archive += little(entry.contents.count, 4) + little(entry.contents.count, 4) + little(entry.name.utf8.count, 2) + little(0, 2)
            archive += Data(entry.name.utf8) + entry.contents
        }
        return archive
    }
}
