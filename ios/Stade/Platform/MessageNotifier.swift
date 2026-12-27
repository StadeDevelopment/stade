import ImageIO
import Observation
import StadeKit
import StadeUI
import SwiftUI
import UserNotifications

struct ChatShortcut: Equatable {
    let key: String
    let title: String
}

@MainActor
protocol NotificationPresenting {
    func requestAccess() async
    func show(_ notification: LocalNotification)
    func remove(_ identifiers: [String])
    func removeAll()
    func currentShortcuts() -> [ChatShortcut]
    func setShortcuts(_ shortcuts: [ChatShortcut])
}

@MainActor
@Observable
final class MessageNotifier {
    static let shared = MessageNotifier(SystemNotifications())
    private static let shortcutLimit = 4

    var openRequest: String?
    @ObservationIgnored private let presenter: any NotificationPresenting
    @ObservationIgnored private var planner = NotificationPlanner()
    @ObservationIgnored private var showsPreviews = false
    @ObservationIgnored private var allowsShortcuts = false

    init(_ presenter: any NotificationPresenting) { self.presenter = presenter }

    func unlocked(_ settings: PlatformSettings) async {
        if settings.notificationsEnabled { await presenter.requestAccess() }
    }

    func update(_ chats: [NotificationChat], settings: PlatformSettings, openChat: String?, strings: AppStrings, otherKeys: Set<String> = []) {
        if showsPreviews && settings.notificationsHideContent { presenter.removeAll() }
        showsPreviews = !settings.notificationsHideContent
        allowsShortcuts = showsPreviews && settings.conversationShortcuts && settings.notificationsEnabled
        let keys = otherKeys.union(chats.map(\.key))
        presenter.setShortcuts(allowsShortcuts ? presenter.currentShortcuts().filter { keys.contains($0.key) } : [])
        for action in planner.plan(chats, settings: settings, openChat: openChat, strings: strings) {
            switch action {
            case .remove(let identifiers): presenter.remove(identifiers)
            case .show(let notification): show(notification)
            }
        }
    }

    func show(_ notification: LocalNotification) {
        presenter.show(notification)
        guard allowsShortcuts, let chat = notification.chat else { return }
        let others = presenter.currentShortcuts().filter { $0.key != chat.key }
        presenter.setShortcuts(Array(([ChatShortcut(key: chat.key, title: chat.title)] + others).prefix(Self.shortcutLimit)))
    }

    func becameActive() { presenter.removeAll() }
    func opened(_ key: String) { presenter.remove([LocalNotification.id(of: key)]) }
    func locked() { planner.reset() }

    func wiped() {
        planner.reset()
        openRequest = nil
        presenter.removeAll()
        presenter.setShortcuts([])
    }

    func takeOpenRequest() -> String? {
        defer { openRequest = nil }
        return openRequest
    }
}

extension AppModel {
    func notificationChats(mutes: some ChatMuteReading, archived: Set<String> = []) -> [NotificationChat] {
        snapshot.chats.map {
            var chat = NotificationChat(key: ChatKey.contact($0.id), title: $0.nickname, unread: $0.unread, preview: $0.preview)
            chat.isMuted = mutes.isMuted(chat.key)
            chat.isArchived = archived.contains(chat.key)
            return chat
        }
    }
}

@MainActor
final class SystemNotifications: NotificationPresenting {
    static let keyName = "chat"
    static let shortcutType = "dev.stade.chat"

    private var waiting = [String: UUID]()
    private var center: UNUserNotificationCenter { .current() }

    func requestAccess() async { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }

    func show(_ notification: LocalNotification) {
        let ticket = UUID()
        waiting[notification.id] = ticket
        Task { await deliver(notification, ticket) }
    }

    private func deliver(_ notification: LocalNotification, _ ticket: UUID) async {
        let status = await center.notificationSettings().authorizationStatus
        guard waiting[notification.id] == ticket else { return }
        waiting[notification.id] = nil
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        content.threadIdentifier = notification.id
        let picture = notification.chat.flatMap(NotificationPicture.file)
        defer { if let picture { try? FileManager.default.removeItem(at: picture) } }
        if let chat = notification.chat { content.userInfo = [Self.keyName: chat.key] }
        if let picture, let attachment = try? UNNotificationAttachment(identifier: "avatar", url: picture) { content.attachments = [attachment] }
        try? await center.add(UNNotificationRequest(identifier: notification.id, content: content, trigger: nil))
    }

    func remove(_ identifiers: [String]) {
        for identifier in identifiers { waiting[identifier] = nil }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func removeAll() {
        waiting = [:]
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    func currentShortcuts() -> [ChatShortcut] {
        (UIApplication.shared.shortcutItems ?? []).compactMap { item in
            guard item.type == Self.shortcutType, let key = item.userInfo?[Self.keyName] as? String else { return nil }
            return ChatShortcut(key: key, title: item.localizedTitle)
        }
    }

    func setShortcuts(_ shortcuts: [ChatShortcut]) {
        guard shortcuts != currentShortcuts() else { return }
        UIApplication.shared.shortcutItems = shortcuts.map {
            UIApplicationShortcutItem(
                type: Self.shortcutType, localizedTitle: $0.title, localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "person.crop.circle.fill"),
                userInfo: [Self.keyName: $0.key as NSString]
            )
        }
    }
}

@MainActor
enum NotificationPicture {
    private static let size: CGFloat = 96
    private static let photoLimit = 1800 * 1024
    private static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stade-notifications", isDirectory: true)

    static func clear() { try? FileManager.default.removeItem(at: folder) }

    static func file(for chat: NotificationChat) -> URL? {
        guard let data = Self.data(for: chat) else { return nil }
        return try? write(data)
    }

    static func write(_ data: Data) throws -> URL {
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        let file = folder.appendingPathComponent("avatar-" + UUID().uuidString + ".png")
        try data.write(to: file, options: .completeFileProtectionUntilFirstUserAuthentication)
        return file
    }

    static func data(for chat: NotificationChat) -> Data? {
        let picture = chat.avatar.flatMap(photo).map { AnyView(Image(uiImage: $0).resizable().scaledToFill()) }
            ?? AnyView(PlatformAvatar(name: chat.title, size: size, paletteIndex: chat.paletteIndex))
        let renderer = ImageRenderer(content: picture.frame(width: size, height: size).clipShape(Circle()))
        renderer.scale = 2
        return renderer.uiImage?.pngData()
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
