import ImageIO
import Observation
import StadeKit
import StadeUI
import SwiftUI
import UserNotifications

@MainActor
protocol NotificationPresenting {
    func requestAccess() async
    func show(_ notification: LocalNotification)
    func remove(_ identifiers: [String])
    func removeAll()
    func setShortcuts(_ chats: [NotificationChat])
}

@MainActor
@Observable
final class MessageNotifier {
    static let shared = MessageNotifier(SystemNotifications())
    private static let shortcutLimit = 4

    var openRequest: String?
    @ObservationIgnored private let presenter: any NotificationPresenting
    @ObservationIgnored private var planner = NotificationPlanner()
    @ObservationIgnored private var shortcuts = [NotificationChat]()

    init(_ presenter: any NotificationPresenting) { self.presenter = presenter }

    func unlocked(_ settings: PlatformSettings) async {
        if settings.notificationsEnabled { await presenter.requestAccess() }
    }

    func update(_ chats: [NotificationChat], settings: PlatformSettings, openChat: String?, strings: AppStrings) {
        if settings.notificationsHideContent || !settings.conversationShortcuts || !settings.notificationsEnabled { forgetShortcuts() }
        let kept = shortcuts.filter { shortcut in chats.contains { $0.key == shortcut.key } }
        if kept.count != shortcuts.count { publish(kept) }
        for action in planner.plan(chats, settings: settings, openChat: openChat, strings: strings) {
            switch action {
            case .remove(let identifiers): presenter.remove(identifiers)
            case .show(let notification):
                presenter.show(notification)
                if settings.conversationShortcuts, let chat = notification.chat {
                    publish(Array(([chat] + shortcuts.filter { $0.key != chat.key }).prefix(Self.shortcutLimit)))
                }
            }
        }
    }

    func show(_ notification: LocalNotification) { presenter.show(notification) }
    func becameActive() { presenter.removeAll() }
    func opened(_ key: String) { presenter.remove([LocalNotification.id(of: key)]) }
    func locked() { planner.reset() }

    func wiped() {
        planner.reset()
        openRequest = nil
        presenter.removeAll()
        shortcuts = []
        presenter.setShortcuts([])
    }

    func takeOpenRequest() -> String? {
        defer { openRequest = nil }
        return openRequest
    }

    private func forgetShortcuts() { if !shortcuts.isEmpty { publish([]) } else { presenter.setShortcuts([]) } }

    private func publish(_ chats: [NotificationChat]) {
        shortcuts = chats
        presenter.setShortcuts(chats)
    }
}

extension AppModel {
    func notificationChats(archived: Set<String> = []) -> [NotificationChat] {
        let muted = snapshot.settings.platform.mutedChats
        return snapshot.chats.map {
            var chat = NotificationChat(key: ChatKey.contact($0.id), title: $0.nickname, unread: $0.unread, preview: $0.preview)
            chat.isMuted = muted.contains(chat.key)
            chat.isArchived = archived.contains(chat.key)
            return chat
        }
    }

    func setMuted(_ isMuted: Bool, _ key: String) async {
        await perform {
            try await $0.update {
                if isMuted { $0.platform.mutedChats.insert(key) } else { $0.platform.mutedChats.remove(key) }
            }
        }
    }
}

@MainActor
final class SystemNotifications: NotificationPresenting {
    static let keyName = "chat"
    static let shortcutType = "dev.stade.chat"

    private var center: UNUserNotificationCenter { .current() }

    func requestAccess() async { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }

    func show(_ notification: LocalNotification) {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        content.threadIdentifier = notification.id
        if let chat = notification.chat {
            content.userInfo = [Self.keyName: chat.key]
            if let picture = NotificationPicture.file(for: chat),
               let attachment = try? UNNotificationAttachment(identifier: "avatar", url: picture) {
                content.attachments = [attachment]
            }
        }
        center.add(UNNotificationRequest(identifier: notification.id, content: content, trigger: nil))
    }

    func remove(_ identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func removeAll() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    func setShortcuts(_ chats: [NotificationChat]) {
        let items = chats.map {
            UIApplicationShortcutItem(
                type: Self.shortcutType, localizedTitle: $0.title, localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "person.crop.circle.fill"),
                userInfo: [Self.keyName: $0.key as NSString]
            )
        }
        if UIApplication.shared.shortcutItems ?? [] != items { UIApplication.shared.shortcutItems = items }
    }
}

@MainActor
enum NotificationPicture {
    private static let size: CGFloat = 96
    private static let photoLimit = 1800 * 1024

    static func file(for chat: NotificationChat) -> URL? {
        let picture = chat.avatar.flatMap(photo).map { AnyView(Image(uiImage: $0).resizable().scaledToFill()) }
            ?? AnyView(PlatformAvatar(name: chat.title, size: size, paletteIndex: chat.paletteIndex))
        let renderer = ImageRenderer(content: picture.frame(width: size, height: size).clipShape(Circle()))
        renderer.scale = 2
        guard let data = renderer.uiImage?.pngData() else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("avatar-" + UUID().uuidString + ".png")
        guard (try? data.write(to: file, options: .completeFileProtectionUntilFirstUserAuthentication)) != nil else { return nil }
        return file
    }

    private static func photo(_ data: Data) -> UIImage? {
        guard data.count <= photoLimit, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: size * 2
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }
}

final class PlatformAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let item = options.shortcutItem { PlatformSceneDelegate.open(item) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = PlatformSceneDelegate.self
        return configuration
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let key = response.notification.request.content.userInfo[await SystemNotifications.keyName] as? String
        await MainActor.run { MessageNotifier.shared.openRequest = key }
    }
}

final class PlatformSceneDelegate: NSObject, UIWindowSceneDelegate {
    static func open(_ item: UIApplicationShortcutItem) {
        guard item.type == SystemNotifications.shortcutType else { return }
        MessageNotifier.shared.openRequest = item.userInfo?[SystemNotifications.keyName] as? String
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool {
        Self.open(item)
        return true
    }
}
