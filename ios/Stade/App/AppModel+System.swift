import StadeKit
import StadeUI
import SwiftUI

struct InviteProgress: Equatable {
    static let limit = Duration.seconds(300)

    let contactID: String
    let name: String
    let addresses: [String]

    var isLocalOnly: Bool { addresses.allSatisfy { !$0.hasPrefix("tor://") } }
}

enum InviteAnswer: Equatable {
    case joining(InviteProgress)
    case waiting(String)
    case known(String)
    case refused(String)
}

private struct SnapshotMutes: ChatMuteReading {
    let keys: Set<String>
    func isMuted(_ chatKey: String) -> Bool { keys.contains(chatKey) }
}

extension Route {
    init?(chatKey: String) {
        for (prefix, route) in [(ChatKey.group(""), Route.group), (ChatKey.stadium(""), Route.stadium)] where chatKey.hasPrefix(prefix) {
            self = route(String(chatKey.dropFirst(prefix.count)), nil)
            return
        }
        guard chatKey.hasPrefix("STADE-") else { return nil }
        self = .chat(chatKey)
    }

    var chatKey: String? {
        switch self {
        case .chat(let id, _): ChatKey.contact(id)
        case .group(let id, _): ChatKey.group(id)
        case .stadium(let id, _): ChatKey.stadium(id)
        default: nil
        }
    }
}

extension AppModel {
    func note(_ attempt: DialAttempt, for contactID: String) { if isUnlocked { dials.record(attempt, for: contactID) } }

    func notify() async {
        guard let notifier, let session else { return }
        let attributes = (try? await session.chatAttributes()) ?? [:]
        guard snapshot.identity != nil else { return }
        notifier.update(
            notificationChats(attributes), settings: snapshot.settings.platform, openChat: path.last?.chatKey, strings: strings,
            otherKeys: Set(snapshot.stadiums.map { ChatKey.stadium($0.id) })
        )
    }

    func notificationChats(_ attributes: [String: ChatAttributes]) -> [NotificationChat] {
        let mutes = SnapshotMutes(keys: Set(
            snapshot.chats.filter(\.isMuted).map { ChatKey.contact($0.id) } + snapshot.groups.filter(\.isMuted).map { ChatKey.group($0.id) }
        ))
        var chats = notificationChats(mutes: mutes, archived: Set(attributes.filter(\.value.isArchived).keys))
        for index in chats.indices { chats[index].avatar = attributes[chats[index].key]?.avatar }
        return chats + snapshot.groups.map { group in
            let key = ChatKey.group(group.id)
            var chat = NotificationChat(key: key, title: group.name, unread: group.unread, preview: group.preview)
            chat.isMuted = mutes.isMuted(key)
            chat.isArchived = attributes[group.id]?.isArchived == true
            return chat
        }
    }

    func followRooms(_ session: StadeSession) {
        Task { [weak self] in
            for await event in session.events { await self?.announce(event) }
        }
    }

    func announce(_ event: SessionEvent) async {
        if isUnlocked { for tools in composers.allObjects { tools.report(event) } }
        let notification: LocalNotification?
        switch event {
        case .removedFromGroup(let id, let name):
            notification = NotificationPlanner.removedFromGroup(
                name, key: ChatKey.group(id), isArchived: await isArchived(id), settings: snapshot.settings.platform, strings: strings
            )
        case .stadiumMessage(let id): notification = await announcement(ofStadium: id)
        default: notification = nil
        }
        if isUnlocked, let notification { notifier?.show(notification) }
    }

    private func isArchived(_ id: String) async -> Bool { (try? await session?.chatAttributes()[id]?.isArchived) ?? false }

    private func announcement(ofStadium id: String) async -> LocalNotification? {
        guard let current = try? await session?.snapshot(), let stadium = current.stadiums.first(where: { $0.id == id }) else { return nil }
        let archived = Set(((try? await session?.chatAttributes()) ?? [:]).filter(\.value.isArchived).keys)
        guard !stadium.isMuted, !archived.contains(id) else { return nil }
        let key = ChatKey.stadium(id)
        guard UIApplication.shared.applicationState == .background || path.last?.chatKey != key else { return nil }
        let unread = current.chats.filter { !archived.contains($0.id) }.reduce(0) { $0 + $1.unread }
            + current.groups.filter { !archived.contains($0.id) }.reduce(0) { $0 + $1.unread }
        var chat = NotificationChat(key: key, title: stadium.name, unread: unread, preview: stadium.preview)
        chat.avatar = attributes[id]?.avatar
        return NotificationPlanner.stadiumMessage(chat, unread: unread, settings: current.settings.platform, strings: strings)
    }

    func openNotifiedChat() {
        guard isUnlocked, let key = notifier?.takeOpenRequest(), let route = Route(chatKey: key) else { return }
        let exists = switch route {
        case .chat(let id, _): snapshot.chats.contains { $0.id == id }
        case .group(let id, _): snapshot.groups.contains { $0.id == id }
        case .stadium(let id, _): snapshot.stadiums.contains { $0.id == id }
        default: false
        }
        guard exists else { return }
        show(route)
        notifier?.opened(key)
    }

    func forgetSystemTraces() {
        notifier?.wiped()
        PlatformPreferences(defaults: defaults).eraseAfterWipe()
        SharedInbox.shared.clear()
        clipboard.forget()
        NotificationPicture.clear()
        dials.clear()
    }

    func importSharedStickers(_ inbox: SharedInbox = .shared) async -> StickerImportResult? {
        let files = inbox.takeStickers()
        guard isUnlocked, !files.isEmpty else { return nil }
        return await perform { try await $0.importStickers(files.map { ($0.name, $0.contents) }) }
    }

    func radarMinutes() async -> Int { await session?.radarAdmissionMinutes ?? 0 }

    func dismissVersionNotice() async { await perform { await $0.clearVersionMismatch() } }

    func retryConnection(_ contactID: String) async {
        dials.clear(contactID)
        await link?.retry(contactID)
        guard let addresses = try? await session?.addresses(of: contactID) else { return }
        dialLocally(addresses, contactID: contactID)
    }

    func reachLocalContacts() {
        for chat in snapshot.chats where !chat.isConnected {
            Task { if let addresses = try? await session?.addresses(of: chat.id) { dialLocally(addresses, contactID: chat.id) } }
        }
    }

    func dialLocally(_ addresses: [String], contactID: String) {
        guard case .ready = localNetwork else { return }
        for address in addresses where address.hasPrefix("lan://") { Task { _ = await connect(to: address, contactID: contactID) } }
    }

    func verifyBackup(_ file: URL, passphrase: String) async -> Result<BackupContents, BackupFailure> {
        await Task.detached {
            do {
                return .success(try BackupFile.verify(file, passphrase: passphrase))
            } catch {
                return .failure(error as? BackupFailure ?? .damaged)
            }
        }.value
    }

    func answerInvitation(_ code: String, alias: String) async -> InviteAnswer {
        let entered = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let invitation = try? Invitation.parse(entered).get()
        let isKnown = snapshot.chats.contains { $0.id == invitation?.stadeID }
        switch await accept(entered, alias: alias) {
        case .added(let name):
            guard let invitation, !invitation.addresses.isEmpty else { return .waiting(strings(.inviteAcceptedNoAddr)) }
            dialLocally(invitation.addresses, contactID: invitation.stadeID)
            return .joining(InviteProgress(contactID: invitation.stadeID, name: name, addresses: invitation.addresses))
        case .updated(let name): return .known(isKnown ? strings(.alreadyAdded, invitation?.stadeID ?? "") : strings(.contactAdded, name))
        case .refused(let failure): return .refused(text(for: failure, entered))
        case .differentKeys: return .refused(strings(.inviteDifferentKeys))
        case .failed: return .refused(strings(.operationFailed))
        }
    }

    func isJoined(_ progress: InviteProgress) -> Bool { snapshot.chats.contains { $0.id == progress.contactID && $0.isConnected } }

    func dialLines(_ progress: InviteProgress) -> [String] {
        let known = dials.attempts[progress.contactID] ?? [:]
        return progress.addresses
            .sorted { (known[$0]?.time ?? .distantPast) > (known[$1]?.time ?? .distantPast) }
            .map { "• \($0.prefix(40))…  —  \(dialDetail(known[$0], address: $0))" }
    }

    private func dialDetail(_ attempt: DialAttempt?, address: String) -> String {
        let isOnion = address.hasPrefix("tor://")
        switch attempt?.status {
        case .trying: return strings(.dialConnectingVia, isOnion ? "Tor" : "LAN", attempt?.number ?? 1)
        case .verifying: return strings(.dialHandshaking)
        case .connected: return strings(.dialConnectedOk)
        case .unreachable: return strings(.dialConnectFailedRetry, strings(.dialUnreachableTimeout))
        case .refused: return strings(.dialHandshakeFailedRetry)
        case nil: break
        }
        guard isOnion else {
            if case .ready = localNetwork { return strings(.dialQueued) }
            return strings(.dialTransportNotReady)
        }
        return switch onionState {
        case .online, .publishing: strings(.dialQueued)
        case .starting: strings(.dialTransportStarting, torStatus)
        case .off, .suspended, .failed: strings(.dialTransportNotReady)
        }
    }

    private func text(for failure: AcceptFailure, _ entered: String) -> String {
        guard case .invalid(let reason) = failure else { return strings(.inviteOwn) }
        return switch reason {
        case .missingPrefix: strings(.inviteMissingPrefix, String(entered.prefix(8)))
        case .stadeIDInstead: strings(.inviteIsStadeID)
        case .tooShort: strings(.inviteIncomplete)
        case .badVersion: strings(.inviteUnsupportedVersion)
        case .badMagic, .badNickname, .badAddresses: strings(.inviteDamaged)
        case .classicalSignature, .postQuantumSignature: strings(.inviteBadSignature)
        case .trailingBytes: strings(.inviteTooLong)
        }
    }
}

struct FollowsInvite: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var progress: InviteProgress?
    let onJoined: (InviteProgress) -> Void
    let onTimeout: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: progress.map(model.isJoined) ?? false, initial: true) { _, isJoined in
                guard isJoined, let joined = progress else { return }
                progress = nil
                onJoined(joined)
            }
            .task(id: progress) {
                guard progress != nil, (try? await Task.sleep(for: InviteProgress.limit)) != nil else { return }
                progress = nil
                onTimeout()
            }
    }
}

struct DialLines: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    let progress: InviteProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.dialLines(progress), id: \.self) { line in
                Text(line)
                    .typography(.labelSmall)
                    .foregroundStyle(palette.onSurfaceVariant.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("dialAttempts")
    }
}
