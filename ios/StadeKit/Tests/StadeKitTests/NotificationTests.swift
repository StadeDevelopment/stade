import Foundation
import Testing
@testable import StadeKit

private struct PreviewSample: Decodable {
    let body: String
    let preview: String
}

@Suite struct NotificationTests {
    private let strings = AppStrings(.english)

    private func chat(_ key: String, _ unread: Int, _ body: String = "hello", muted: Bool = false, archived: Bool = false) -> NotificationChat {
        let content = MessageBody(body)
        var chat = NotificationChat(
            key: key, title: key.capitalized, unread: unread,
            preview: MessagePreview(kind: content.kind, text: content.content, isOutgoing: false)
        )
        chat.isMuted = muted
        chat.isArchived = archived
        return chat
    }

    private func settings(hiding: Bool, enabled: Bool = true) -> PlatformSettings {
        var settings = PlatformSettings()
        settings.notificationsHideContent = hiding
        settings.notificationsEnabled = enabled
        return settings
    }

    private func shown(_ actions: [NotificationAction]) -> [LocalNotification] {
        actions.compactMap { if case .show(let notification) = $0 { notification } else { nil } }
    }

    private func removed(_ actions: [NotificationAction]) -> [String] {
        actions.flatMap { if case .remove(let identifiers) = $0 { identifiers } else { [String]() } }
    }

    @Test func previewsMatchKotlin() throws {
        let golden: [PreviewSample] = try Golden.load("previews")
        let labels = [
            "<photo>": strings(.photoMessage), "<voice>": strings(.voiceMessage), "<video>": strings(.videoMessage),
            "<sticker>": strings(.stickerMessage), "<unsupported>": strings(.unsupportedMessage)
        ]
        for sample in golden {
            let content = MessageBody(sample.body)
            let preview = MessagePreview(kind: content.kind, text: content.content, isOutgoing: false)
            #expect(strings.notificationBody(preview) == labels[sample.preview] ?? sample.preview)
        }
        #expect(strings.notificationBody(nil) == "New message")
        let split = MessagePreview(kind: .text, text: String(repeating: "x", count: 119) + "🧅", isOutgoing: false)
        #expect(strings.notificationBody(split) == String(repeating: "x", count: 119))
    }

    @Test func messagesFromBeforeTheUnlockStaySilent() {
        var planner = NotificationPlanner()
        #expect(planner.plan([chat("ada", 3)], settings: settings(hiding: false), openChat: nil, strings: strings).isEmpty)
        #expect(planner.plan([chat("ada", 3)], settings: settings(hiding: false), openChat: nil, strings: strings).isEmpty)
        planner.reset()
        #expect(planner.plan([chat("ada", 9)], settings: settings(hiding: false), openChat: nil, strings: strings).isEmpty)
    }

    @Test func hiddenContentShowsOnlyTheTotal() {
        var planner = NotificationPlanner()
        _ = planner.plan([chat("ada", 0), chat("bo", 2), chat("old", 5, archived: true)], settings: settings(hiding: true), openChat: nil, strings: strings)
        let actions = planner.plan(
            [chat("ada", 1, "secret"), chat("bo", 2), chat("old", 5, archived: true)], settings: settings(hiding: true), openChat: nil,
            strings: strings
        )
        let expected = LocalNotification(id: LocalNotification.hiddenID, title: "Stade", body: "You have 3 new messages")
        #expect(actions == [.show(expected)])
        #expect(!String(describing: actions).lowercased().contains("ada") && !String(describing: actions).contains("secret"))
    }

    @Test func visibleContentNamesTheChat() {
        var planner = NotificationPlanner()
        _ = planner.plan([chat("ada", 0)], settings: settings(hiding: false), openChat: nil, strings: strings)
        let actions = planner.plan([chat("ada", 1, "hi\nthere"), chat("new", 1)], settings: settings(hiding: false), openChat: nil, strings: strings)
        #expect(shown(actions).map(\.id) == ["chat.ada", "chat.new"])
        #expect(shown(actions)[0].title == "Ada" && shown(actions)[0].body == "hi")
    }

    @Test(arguments: [true, false]) func mutedArchivedAndOpenChatsAreSilent(hiding: Bool) {
        var planner = NotificationPlanner()
        _ = planner.plan([], settings: settings(hiding: hiding), openChat: nil, strings: strings)
        let chats = [chat("muted", 1, muted: true), chat("archived", 1, archived: true), chat("open", 1)]
        #expect(shown(planner.plan(chats, settings: settings(hiding: hiding), openChat: "open", strings: strings)).isEmpty)
        #expect(shown(planner.plan(chats + [chat("off", 1)], settings: settings(hiding: hiding, enabled: false), openChat: nil, strings: strings)).isEmpty)
    }

    @Test func readingRemovesTheNotifications() {
        var planner = NotificationPlanner()
        _ = planner.plan([chat("ada", 1), chat("bo", 1)], settings: settings(hiding: true), openChat: nil, strings: strings)
        #expect(removed(planner.plan([chat("ada", 0), chat("bo", 1)], settings: settings(hiding: true), openChat: nil, strings: strings)) == ["chat.ada"])
        #expect(removed(planner.plan([], settings: settings(hiding: true), openChat: nil, strings: strings)) == ["chat.bo", LocalNotification.hiddenID])
    }

    @Test func leavingAGroupNamesItOnlyWhenContentIsVisible() {
        let visible = NotificationPlanner.removedFromGroup("Band", key: "grp_1", isArchived: false, settings: settings(hiding: false), strings: strings)
        #expect(visible?.body == "You were removed from Band")
        #expect(NotificationPlanner.removedFromGroup("Band", key: "grp_1", isArchived: false, settings: settings(hiding: true), strings: strings) == nil)
        #expect(NotificationPlanner.removedFromGroup("Band", key: "grp_1", isArchived: true, settings: settings(hiding: false), strings: strings) == nil)
    }
}

@Suite struct SharedContentTests {
    @Test func sharedFilesAreRecognisedByContent() {
        #expect(SharedContent(name: "a.txt", contents: Data(" STADE2-ABC\n".utf8)) == .invitation("STADE2-ABC"))
        let pictures: [[UInt8]] = [
            [0x89, 0x50, 0x4e, 0x47, 0, 0], [0xff, 0xd8, 0xff, 0xe0], Array("GIF89a".utf8), Array("RIFF".utf8) + [1, 2, 3, 4] + Array("WEBP".utf8),
            [0x50, 0x4b, 3, 4, 0], [0x50, 0x4b, 5, 6]
        ]
        for picture in pictures {
            #expect(SharedContent(name: "x", contents: Data(picture)) == .sticker(SharedFile(name: "x", contents: Data(picture))))
        }
    }

    @Test func everythingElseIsRefused() throws {
        for contents in ["", "hello", "STADE2-", "STADE2-A B", "STADE1-ABC", "RIFF1234WAVE", "GIF", "PK"] {
            #expect(SharedContent(name: "x.png", contents: Data(contents.utf8)) == nil)
        }
        #expect(SharedContent(name: "x", contents: Data("STADE2-".utf8) + Data(repeating: 0x41, count: 128 * 1024)) == nil)
        #expect(SharedContent(name: "x", contents: Data([0x50, 0x4b, 3, 4]) + Data(count: SharedContent.fileLimit)) == nil)
        #expect(SharedContent(contentsOf: FileManager.default.temporaryDirectory) == nil)
        #expect(SharedContent(contentsOf: URL(fileURLWithPath: "/nowhere/x.png")) == nil)
    }
}
