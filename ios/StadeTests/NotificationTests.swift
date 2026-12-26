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
    var shortcuts = [String]()
    var asked = 0
    var cleared = 0

    func requestAccess() async { asked += 1 }
    func show(_ notification: LocalNotification) { shown.append(notification) }
    func remove(_ identifiers: [String]) { removed += identifiers }
    func removeAll() { cleared += 1 }
    func setShortcuts(_ chats: [NotificationChat]) { shortcuts = chats.map(\.key) }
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
        let file = try #require(NotificationPicture.file(for: chat))
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(UIImage(contentsOfFile: file.path)?.size == CGSize(width: 192, height: 192))
        var hostile = chat
        hostile.avatar = Data("not a picture".utf8)
        let fallback = try #require(NotificationPicture.file(for: hostile))
        try FileManager.default.removeItem(at: fallback)
    }

    @Test func mutingIsKeptByTheModel() async throws {
        let tests = AppModelTests()
        let model = await tests.unlockedModel()
        guard case .added = await model.accept(try tests.syntheticInvitation(), alias: "") else {
            Issue.record("The synthetic invitation was refused")
            return
        }
        let key = try #require(model.notificationChats().first).key
        await model.setMuted(true, key)
        #expect(model.notificationChats().first?.isMuted == true)
        await model.setMuted(false, key)
        #expect(model.notificationChats().first?.isMuted == false)
        #expect(model.notificationChats(archived: [key]).first?.isArchived == true)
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
}
