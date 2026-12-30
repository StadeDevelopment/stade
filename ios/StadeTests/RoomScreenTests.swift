import StadeKit
import StadeUI
import SwiftUI
import Testing
import UIKit
@testable import Stade

@MainActor
@Suite("Group and Stadium screens", .serialized)
struct RoomScreenTests {
    private struct Pair {
        let owner: AppModel
        let guest: AppModel
        let ownerID: String
        let guestID: String

        @MainActor func wipe() async {
            await owner.wipe()
            await guest.wipe()
        }
    }

    private func soon(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func pair(_ port: UInt16) async throws -> Pair {
        let owner = await LocalNetworkTests.Device("Deniz", port: port).model
        let guest = await LocalNetworkTests.Device("Mira", port: port + 1).model
        await owner.allowLocalConnections(true)
        await guest.allowLocalConnections(true)
        #expect(await soon { !owner.localAddresses.isEmpty && !guest.localAddresses.isEmpty })
        await guest.perform { try await $0.openInvitationWindow() }
        #expect(await owner.accept(await guest.makeInvitation(), alias: "") == .added("Mira"))
        let guestID = try #require(guest.snapshot.identity?.stadeID), ownerID = try #require(owner.snapshot.identity?.stadeID)
        #expect(await owner.connect(to: guest.localAddresses[0].shortText, contactID: guestID) == .connected)
        #expect(await soon { guest.snapshot.chats.first?.isConnected == true })
        return Pair(owner: owner, guest: guest, ownerID: ownerID, guestID: guestID)
    }

    private func record(_ name: String, _ model: AppModel, dark: Bool = true, @ViewBuilder _ view: () -> some View) async throws {
        let picture = try Snapshotter(RoomStage(screen: view).appLocale(.turkish).environment(model), dark: dark)
        defer { picture.close() }
        try await Task.sleep(for: .milliseconds(500))
        try await picture.record("room-" + name)
    }

    private func alone() async throws -> AppModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
        let model = AppModel(
            directory: { directory }, deviceSecret: MemoryDeviceSecret(), biometrics: MemoryBiometricVault(),
            defaults: UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!
        )
        await model.open()
        await model.create(pin: SyntheticPins().current, nickname: "Deniz")
        return model
    }

    @Test func aCardGivesWayToTheStadiumAndToAnInvitation() async throws {
        let model = try await alone()
        let id = try #require(await model.perform { try await $0.createStadium(named: "Saha") })
        model.show(.stadium(id))
        model.openCard(.joinStadium)
        model.show(.stadium(id))
        #expect(model.card == nil && model.path == [.stadium(id)])
        model.openCard(.group)
        model.showPendingInvitation()
        #expect(model.card == .group)
        model.receive(URL(fileURLWithPath: "/synthetic-missing.stade"))
        model.showPendingInvitation()
        #expect(model.card == nil && model.path.isEmpty && model.tab == .add && model.creation == .contact)
        #expect(model.takePendingInvitation() != nil)
        model.openCard(.contact)
        model.receive(URL(fileURLWithPath: "/synthetic-missing.stade"))
        model.showPendingInvitation()
        #expect(model.card == .contact)
        await model.wipe()
        #expect(model.card == nil)
    }

    @Test func radarStaysOpenWhenTheWindowGrows() async throws {
        let model = try await alone()
        let phone = try Snapshotter(PhoneLayout().modifier(TextEnvironment(strings: model.strings)).environment(model))
        model.show(.radar)
        for _ in 0..<50 where model.tab != .radar { try await Task.sleep(for: .milliseconds(100)) }
        phone.close()
        #expect(model.tab == .radar && model.panelRoute == .radar)
        model.show(.settings)
        #expect(model.panelRoute == .settings)
        model.create(.contact)
        #expect(model.panelRoute == nil)
    }

    @Test func aRowTellsItsStateAndOffersItsActions() async throws {
        let model = try await alone()
        let id = try #require(await model.perform { try await $0.createGroup(named: "Hafta sonu") })
        func room() throws -> RoomSummary { .group(try #require(model.group(id))) }
        func offered() throws -> [AppText] { try RoomAction.all(for: room(), model.attributes[id] ?? ChatAttributes(), model).map(\.title) }
        #expect(try offered() == [.archiveChatAction, .pinChatAction, .muteChatAction])
        #expect(try model.summary(of: room(), model.attributes[id] ?? ChatAttributes()) == "Hafta sonu, " + model.strings(.noMessages))
        await model.perform { try await $0.setPinned(true, chat: id) }
        await model.perform { try await $0.setArchived(true, chat: id) }
        await model.setMuted(try room(), true)
        #expect(try offered() == [.unarchiveChatAction, .unpinChatAction, .unmuteChatAction])
        let spoken = try model.summary(of: room(), model.attributes[id] ?? ChatAttributes())
        #expect(spoken.contains(model.strings(.pinChatAction)) && spoken.contains(model.strings(.muteChatAction)))
        await model.wipe()
    }

    @Test func theMemberListShowsTheOwnPicture() async throws {
        let model = try await alone()
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 32, height: 32)) }
        await model.setAvatar(picture)
        let id = try #require(await model.perform { try await $0.createGroup(named: "Hafta sonu") })
        let detail = try #require(await model.perform { try await $0.group(id) } ?? nil)
        let own = try #require(detail.members.first { $0.isSelf })
        #expect(model.profile.avatar != nil && model.picture(of: own, in: [:]) == model.profile.avatar)
        await model.wipe()
    }

    @Test func aStoppedSearchIsNoFailure() async throws {
        let model = try await alone()
        let search = Task { await model.searchMessages("synthetic") }
        search.cancel()
        #expect(await search.value.isEmpty && !model.showsFailure)
        await model.perform { _ in throw CancellationError() }
        #expect(!model.showsFailure)
        await model.wipe()
    }

    @Test func aGroupIsMadeJoinedAndLosesItsMembers() async throws {
        let pair = try await pair(47_710), owner = pair.owner, guest = pair.guest
        let members = [pair.guestID]
        let id = try #require(await owner.perform { try await $0.createGroup(named: "Hafta sonu", inviting: members) })
        #expect(owner.group(id)?.isCreator == true)
        #expect(await soon { guest.group(id) != nil && owner.group(id)?.memberCount == 2 })
        let detail = try #require(await owner.perform { try await $0.group(id) } ?? nil)
        #expect(detail.members.allSatisfy { $0.signingKey.count == 32 })
        #expect(await guest.leave(.group(try #require(guest.group(id)))))
        #expect(guest.group(id) == nil)
        #expect(await soon { owner.group(id)?.memberCount == 1 })
        await owner.perform { try await $0.invite(members, toGroup: id) }
        #expect(await soon { guest.group(id) != nil })
        try await record("group-members", owner) { GroupMembersScreen(groupID: id) }
        let kicked = await owner.room { try await $0.removeMember(members[0], fromGroup: id) }
        #expect((try? kicked?.get()) != nil)
        #expect(await soon { guest.group(id) == nil })
        let again = await owner.room { try await $0.removeMember(members[0], fromGroup: id) }
        #expect(throws: RoomFailure.unknownMember) { try again?.get() }
        await pair.wipe()
    }

    @Test func aStadiumIsJoinedWithItsCodeAndToldApart() async throws {
        let pair = try await pair(47_720), owner = pair.owner, guest = pair.guest
        let id = try #require(await owner.perform { try await $0.createStadium(named: "Haftalık bülten") })
        #expect(owner.stadium(id)?.createdAt ?? 0 > 0)
        let onion = try #require(await owner.perform { try await $0.onionAddress().text })
        let missing = await owner.room { try await $0.stadiumInvitation(id, addresses: ["127.0.0.1:1"]) }
        #expect(throws: RoomFailure.noAddress) { try missing?.get() }
        let made = await owner.room { try await $0.stadiumInvitation(id, addresses: [onion]) }
        let code = try #require(try made?.get())
        let own = await owner.room { try await $0.joinStadium(code) }
        #expect(throws: RoomFailure.ownInvitation) { try own?.get() }
        let wrong = await guest.room { try await $0.joinStadium("STADE2-AAAA") }
        #expect(throws: RoomFailure.notAnInvitation) { try wrong?.get() }
        let started = await guest.room { try await $0.joinStadium(code) }
        let join = try #require(try started?.get())
        #expect(await guest.waitForStadium(join))
        #expect(guest.stadium(id)?.isOwner == false)
        #expect(await soon { owner.stadium(id)?.subscriberCount == 1 })
        #expect(await owner.perform { try await $0.subscribers(ofStadium: id) } == [pair.guestID])
        await owner.perform { try await $0.setAbout("Her pazar yayınlanan sentetik bülten.", ofStadium: id) }
        #expect(await soon { guest.stadium(id)?.about.isEmpty == false })
        for dark in [true, false] {
            let theme = dark ? "-dark" : "-light"
            try await record("stadium-info-owner" + theme, owner, dark: dark) { StadiumInfoScreen(stadiumID: id) }
            try await record("stadium-info-subscriber" + theme, guest, dark: dark) { StadiumInfoScreen(stadiumID: id) }
            try await record("stadium-manage" + theme, owner, dark: dark) { ManageStadiumScreen(stadiumID: id) }
        }
        let stadium = try #require(owner.stadium(id))
        try await record("stadium-invite", owner) { StadiumInviteDialog(stadium: stadium) {} }
        try await record("rows", owner) {
            VStack(spacing: 0) {
                ForEach(owner.snapshot.rooms) { room in RoomRow(room: room, onOpen: {}, onHold: {}) }
                Spacer()
            }
        }
        await owner.deleteStadium(id)
        #expect(await soon { guest.stadium(id) == nil })
        await pair.wipe()
    }

    private func picture() throws -> MessageImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return try MessageImage(preparing: UIGraphicsImageRenderer(size: CGSize(width: 480, height: 300), format: format).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 480, height: 300))
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 180, y: 90, width: 120, height: 120))
        })
    }

    @Test func aGroupConversationCarriesEverythingBothWays() async throws {
        let pair = try await pair(47_730), owner = pair.owner, guest = pair.guest, members = [pair.guestID]
        let id = try #require(await owner.perform { try await $0.createGroup(named: "Hafta sonu", inviting: members) })
        #expect(await soon { guest.group(id) != nil && owner.group(id)?.memberCount == 2 })
        try await record("group-empty", owner) { GroupScreen(groupID: id) }
        let mine = owner.tools(for: .group(id)), theirs = guest.tools(for: .group(id))
        for tools in [mine, theirs] { await tools.open() }
        func messages(_ model: AppModel) async -> [GroupMessage] { await model.perform { try await $0.groupMessages(id) } ?? [] }

        mine.draft = "Cumartesi yürüyüşe kim geliyor?"
        await mine.send()
        #expect(mine.draft.isEmpty)
        #expect(await soon { await messages(guest).count == 1 })
        let question = try #require(await messages(guest).first)
        #expect(question.senderName == "Deniz" && !question.isOutgoing)
        theirs.replyTarget = ReplyTarget(id: question.id, author: "Deniz", content: question.content)
        theirs.draft = "Ben varım, dokuzda buluşalım"
        await theirs.send()
        #expect(theirs.replyTarget == nil)
        #expect(await soon { await messages(owner).last?.content.replyTo == question.id })
        theirs.pictures = [try picture()]
        theirs.draft = "Rota burası"
        await theirs.send()
        #expect(await soon { await messages(owner).last?.content.caption == "Rota burası" })
        await guest.perform { try await $0.react(with: "👍", toGroupMessage: question.id) }
        #expect(await soon { await messages(owner).first?.reactions.map(\.emoji) == ["👍"] })
        #expect(await soon { await messages(owner).first.map { $0.deliveredCount == 1 && $0.recipientCount == 1 } == true })
        #expect(await soon { owner.group(id)?.unread == 2 })

        await mine.pin([question.id])
        await mine.star([question.id])
        #expect(mine.pinned == [question.id] && mine.starred == [question.id])
        #expect(await mine.find("yürüyüş", .all) == [question.id])
        #expect(await mine.find("", .media).count == 1)
        #expect(await mine.find("yok", .all).isEmpty)
        for dark in [true, false] {
            try await record("group" + (dark ? "-dark" : "-light"), owner, dark: dark) { GroupScreen(groupID: id) }
        }
        #expect(await soon { owner.group(id)?.unread == 0 })
        await mine.setWallpaper(try picture().data)
        #expect(mine.wallpaper != nil)
        try await record("group-wallpaper", owner) { GroupScreen(groupID: id) }
        mine.draft = "Yarım kalan"
        await mine.leave()
        #expect(await owner.perform { try await $0.draft(in: id) } == "Yarım kalan")
        await mine.delete([question.id])
        #expect(await messages(owner).count == 2)
        #expect(await messages(guest).count == 3)
        await pair.wipe()
    }

    @Test func onlyTheOwnerPostsInAStadium() async throws {
        let pair = try await pair(47_740), owner = pair.owner, guest = pair.guest
        let id = try #require(await owner.perform { try await $0.createStadium(named: "Haftalık bülten") })
        let onion = try #require(await owner.perform { try await $0.onionAddress().text })
        let code = try #require(await owner.perform { try await $0.stadiumInvitation(id, addresses: [onion]) })
        let join = try #require(await guest.perform { try await $0.joinStadium(code) })
        #expect(await guest.waitForStadium(join))
        func posts(_ model: AppModel) async -> [StadiumMessage] { await model.perform { try await $0.stadiumMessages(id) } ?? [] }
        let mine = owner.tools(for: .stadium(id)), theirs = guest.tools(for: .stadium(id))
        for tools in [mine, theirs] { await tools.open() }
        mine.draft = "Bu haftanın sentetik bülteni yayında."
        await mine.send()
        mine.pictures = [try picture()]
        mine.draft = "Kapak"
        await mine.send()
        #expect(await soon { await posts(guest).count == 2 })
        theirs.draft = "Synthetic"
        await theirs.send()
        #expect(theirs.draft == "Synthetic" && theirs.notice?.kind == .error)
        #expect(await posts(guest).count == 2)
        #expect(await posts(owner).count == 2)
        for dark in [true, false] {
            let theme = dark ? "-dark" : "-light"
            try await record("stadium-owner" + theme, owner, dark: dark) { StadiumScreen(stadiumID: id) }
            try await record("stadium-subscriber" + theme, guest, dark: dark) { StadiumScreen(stadiumID: id) }
        }
        #expect(await guest.perform { await $0.isLinked(to: pair.ownerID) } == true)
        await guest.perform { await $0.disconnect() }
        #expect(await soon { await guest.perform { await $0.isLinked(to: pair.ownerID) } == false })
        try await record("stadium-lost", guest) { StadiumScreen(stadiumID: id) }
        let first = try #require(await posts(owner).first?.id)
        await mine.delete([first])
        #expect(await posts(owner).count == 1)
        await pair.wipe()
    }

    @Test func theCreationScreensTakeTheirPlace() async throws {
        let tests = AppModelTests()
        let model = await tests.unlockedModel()
        for name in ["Arda", "Mira", "Selin"] { _ = await model.accept(try tests.syntheticInvitation(name), alias: "") }
        for creation in [HomeCreation.group, .stadium, .joinStadium, .contact] {
            model.create(creation)
            #expect(model.tab == .add && model.creation == creation && model.path.isEmpty)
        }
        for dark in [true, false] {
            for (name, creation) in [("create-group", HomeCreation.group), ("create-stadium", .stadium), ("join-stadium", .joinStadium)] {
                try await record(name + (dark ? "-dark" : "-light"), model, dark: dark) {
                    CreationScreen(creation: creation).overlay(alignment: .bottom) { HomeActionBar() }
                }
            }
        }
        await model.wipe()
    }

    @Test func aRoomThatIsGoneClosesItsScreens() async throws {
        let model = await AppModelTests().unlockedModel()
        let id = try #require(await model.perform { try await $0.createStadium(named: "Synthetic") })
        model.path = [.settings, .stadiumInfo(id), .manageStadium(id)]
        await model.deleteStadium(id)
        #expect(model.path == [.settings])
        #expect(await model.perform { try await $0.officialStadiumChoice() } == .some(nil))
        await model.perform { try await $0.chooseOfficialStadium(false) }
        #expect(await model.perform { try await $0.officialStadiumChoice() } == .some(false))
        await model.wipe()
    }
}

private struct RoomStage<Screen: View>: View {
    @Environment(\.stadePalette) private var palette
    @ViewBuilder let screen: Screen

    var body: some View {
        ZStack {
            palette.background.color.ignoresSafeArea()
            screen
        }
        .foregroundStyle(palette.onBackground.color)
        .tint(palette.primary.color)
        .typography(.bodyMedium)
    }
}
