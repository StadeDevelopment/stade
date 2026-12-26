import StadeKit
import SwiftUI
import Testing
import UIKit
import UserNotifications
@testable import Stade

@MainActor
final class RecordedNotifications: NotificationPresenting {
    var shown = [LocalNotification]()
    var removed = [String]()
    var items = [ChatShortcut]()
    var events = [String]()
    var shortcuts: [String] { items.map(\.key) }
    var asked = 0
    var cleared = 0

    func requestAccess() async { asked += 1 }
    func show(_ notification: LocalNotification) {
        shown.append(notification)
        events.append(notification.id)
    }
    func remove(_ identifiers: [String]) { removed += identifiers }
    func removeAll() {
        cleared += 1
        events.append("clear")
    }
    func currentShortcuts() -> [ChatShortcut] { items }
    func setShortcuts(_ shortcuts: [ChatShortcut]) { items = shortcuts }
}

private struct Mutes: ChatMuteReading {
    var keys = Set<String>()
    func isMuted(_ chatKey: String) -> Bool { keys.contains(chatKey) }
}

@MainActor
@Suite(.serialized)
struct NotificationTests {
    private let strings = AppStrings(.english)
    private let recorded = RecordedNotifications()

    private func chats(_ unread: [Int]) -> [NotificationChat] {
        unread.enumerated().map { NotificationChat(key: "chat\($0.offset)", title: "Person", unread: $0.element, preview: nil) }
    }

    @Test func shortcutsFollowVisibleNotificationsOnly() {
        let notifier = MessageNotifier(recorded)
        var settings = PlatformSettings()
        settings.notificationsHideContent = false
        notifier.update(chats([0, 0, 0, 0, 0]), settings: settings, openChat: nil, strings: strings)
        for index in 0..<5 {
            notifier.update(chats((0..<5).map { $0 <= index ? 1 : 0 }), settings: settings, openChat: nil, strings: strings)
        }
        #expect(recorded.shown.count == 5)
        #expect(recorded.shortcuts == ["chat4", "chat3", "chat2", "chat1"])
        notifier.update(chats([1, 1, 1]), settings: settings, openChat: nil, strings: strings)
        #expect(recorded.shortcuts == ["chat2", "chat1"])
        settings.notificationsHideContent = true
        notifier.update(chats([2, 1, 1]), settings: settings, openChat: nil, strings: strings)
        #expect(recorded.shortcuts.isEmpty)
        #expect(recorded.shown.last?.id == LocalNotification.hiddenID)
    }

    @Test func shortcutsOfRemovedChatsGoAfterARelaunch() {
        recorded.items = ["gone", "chat0", "chat1"].map { ChatShortcut(key: $0, title: "Person") }
        let notifier = MessageNotifier(recorded)
        var settings = PlatformSettings()
        settings.notificationsHideContent = false
        notifier.update(chats([0, 0]), settings: settings, openChat: nil, strings: strings)
        #expect(recorded.shortcuts == ["chat0", "chat1"])
        notifier.update(chats([0, 1]), settings: settings, openChat: nil, strings: strings)
        #expect(recorded.shortcuts == ["chat1", "chat0"])
    }

    @Test func theSystemListIsReadBack() {
        let system = SystemNotifications()
        defer { system.setShortcuts([]) }
        let wanted = [ChatShortcut(key: "a", title: "Ada"), ChatShortcut(key: "grp_b", title: "Room")]
        system.setShortcuts(wanted)
        #expect(system.currentShortcuts() == wanted)
        system.setShortcuts([])
        #expect(system.currentShortcuts().isEmpty && (UIApplication.shared.shortcutItems ?? []).isEmpty)
    }

    @Test func hidingContentTakesBackDeliveredPreviews() {
        let notifier = MessageNotifier(recorded)
        var settings = PlatformSettings()
        settings.notificationsHideContent = false
        notifier.update(chats([0]), settings: settings, openChat: nil, strings: strings)
        notifier.update(chats([1]), settings: settings, openChat: nil, strings: strings)
        #expect(recorded.events == ["chat.chat0"])
        notifier.locked()
        settings.notificationsHideContent = true
        notifier.update(chats([1]), settings: settings, openChat: nil, strings: strings)
        #expect(recorded.events == ["chat.chat0", "clear"])
        notifier.update(chats([2]), settings: settings, openChat: nil, strings: strings)
        #expect(recorded.events == ["chat.chat0", "clear", LocalNotification.hiddenID])
        settings.notificationsHideContent = false
        notifier.update(chats([3]), settings: settings, openChat: nil, strings: strings)
        settings.notificationsHideContent = true
        settings.notificationsEnabled = false
        notifier.update(chats([3]), settings: settings, openChat: nil, strings: strings)
        settings.notificationsEnabled = true
        notifier.update(chats([4]), settings: settings, openChat: nil, strings: strings)
        #expect(recorded.events.suffix(3) == ["chat.chat0", "clear", LocalNotification.hiddenID])
    }

    @Test func lockingAndWipingForget() async {
        let notifier = MessageNotifier(recorded)
        await notifier.unlocked(PlatformSettings())
        #expect(recorded.asked == 1)
        var off = PlatformSettings()
        off.notificationsEnabled = false
        await notifier.unlocked(off)
        #expect(recorded.asked == 1)
        notifier.update(chats([0]), settings: PlatformSettings(), openChat: nil, strings: strings)
        notifier.locked()
        notifier.update(chats([4]), settings: PlatformSettings(), openChat: nil, strings: strings)
        #expect(recorded.shown.isEmpty)
        notifier.openRequest = "chat0"
        notifier.wiped()
        #expect(notifier.takeOpenRequest() == nil && recorded.cleared == 1)
    }

    @Test func avatarsBecomePictures() throws {
        let chat = NotificationChat(key: "a", title: "Ada", unread: 1, preview: nil)
        try FileManager.default.removeItem(at: NotificationPicture.write(try #require(NotificationPicture.data(for: chat))))
        let file = try #require(NotificationPicture.file(for: chat))
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(UIImage(contentsOfFile: file.path)?.size == CGSize(width: 192, height: 192))
        var hostile = chat
        hostile.avatar = Data("not a picture".utf8)
        let fallback = try #require(NotificationPicture.file(for: hostile))
        try FileManager.default.removeItem(at: fallback)
    }

    @Test func mutesComeFromTheConnectedSource() async throws {
        let tests = AppModelTests()
        let model = await tests.unlockedModel()
        guard case .added = await model.accept(try tests.syntheticInvitation(), alias: "") else {
            Issue.record("The synthetic invitation was refused")
            return
        }
        let chat = try #require(model.notificationChats(mutes: Mutes()).first)
        #expect(!chat.isMuted && !chat.isArchived)
        let quiet = model.notificationChats(mutes: Mutes(keys: [chat.key]), archived: [chat.key])
        #expect(quiet.first?.isMuted == true && quiet.first?.isArchived == true)
    }

    @Test func sharedFilesWaitInMemoryAndTheirCopiesAreRemoved() async throws {
        let inbox = SharedInbox()
        let folder = URL.documentsDirectory.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let invitation = folder.appendingPathComponent("synthetic.stadeid")
        let sticker = folder.appendingPathComponent("synthetic.png")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("STADE2-ABC".utf8).write(to: invitation)
        try Data([0x89, 0x50, 0x4e, 0x47, 1]).write(to: sticker)
        try Data("hello".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        await inbox.receive(invitation)
        await inbox.receive(sticker)
        await inbox.receive(outside)
        #expect(!FileManager.default.fileExists(atPath: invitation.path) && !FileManager.default.fileExists(atPath: sticker.path))
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(inbox.refusals == 1)
        #expect(inbox.takeInvitation() == "STADE2-ABC" && inbox.takeInvitation() == nil)
        #expect(inbox.takeStickers().map(\.name) == ["synthetic.png"] && inbox.takeStickers().isEmpty)
    }
    @Test func openedFilesGoWhereTheirContentsBelong() async throws {
        let model = await AppModelTests().unlockedModel()
        let inbox = SharedInbox()
        let folder = URL.documentsDirectory.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picture = folder.appendingPathComponent(UUID().uuidString + ".png")
        let archive = folder.appendingPathComponent(UUID().uuidString + ".zip")
        let invitation = folder.appendingPathComponent(UUID().uuidString + ".stadeid")
        try Data([0x89, 0x50, 0x4e, 0x47, 1]).write(to: picture)
        try Data([0x50, 0x4b, 3, 4, 1]).write(to: archive)
        try Data("STADE2-ABC".utf8).write(to: invitation)
        await model.open(picture, inbox: inbox)?.value
        await model.open(archive, inbox: inbox)?.value
        #expect(model.pendingInvitation == nil && model.tab == .chats)
        #expect(inbox.takeStickers().map(\.name) == [picture.lastPathComponent, archive.lastPathComponent])
        await model.open(invitation, inbox: inbox)?.value
        #expect(model.takePendingInvitation() == .code("STADE2-ABC") && model.tab == .chats)
        #expect(inbox.takeStickers().isEmpty && inbox.takeInvitation() == nil)
        #expect(![picture, archive, invitation].contains { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func onlyFilesTheAppCanUseAreOffered() throws {
        let types = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]])
        #expect(types.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] } == [
            "dev.stade.invitation", "org.webmproject.webp", "public.png", "public.jpeg", "com.compuserve.gif", "public.zip-archive"
        ])
        #expect(types.map { $0["LSHandlerRank"] as? String } == ["Owner", "Alternate"])
    }
}
