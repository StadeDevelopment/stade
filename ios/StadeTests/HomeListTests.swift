import StadeKit
import StadeUI
import SwiftUI
import Testing
import UIKit
@testable import Stade

@MainActor
@Suite("Chat list, archive, search and profile", .serialized)
struct HomeListTests {
    private func filled() async throws -> (model: AppModel, contacts: [String: String], group: String, stadium: String) {
        let tests = AppModelTests()
        let model = await tests.unlockedModel()
        for name in ["Arda", "Mira", "Selin"] { _ = await model.accept(try tests.syntheticInvitation(name), alias: "") }
        let contacts = Dictionary(uniqueKeysWithValues: model.snapshot.chats.map { ($0.nickname, $0.id) })
        let group = try #require(await model.perform { try await $0.createGroup(named: "Hafta sonu") })
        let stadium = try #require(await model.perform { try await $0.createStadium(named: "Bülten") })
        return (model, contacts, group, stadium)
    }

    private func picture(_ color: UIColor) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 240, height: 320)).pngData { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 240, height: 320))
        }
    }

    private func record(_ name: String, _ model: AppModel, dark: Bool = true, @ViewBuilder _ view: () -> some View) async throws {
        let screen = view()
            .typography(.bodyMedium)
            .environment(\.chatStrings, ChatStrings(.turkish))
            .appLocale(.turkish)
            .environment(model)
        let picture = try Snapshotter(screen, dark: dark)
        defer { picture.close() }
        try await Task.sleep(for: .milliseconds(700))
        try await picture.record("home-" + name)
    }

    @Test func aSearchThatMatchesNoChatStillShowsItsMessages() async throws {
        let (model, contacts, group, stadium) = try await filled()
        _ = await model.send("Yarın sabah erkenden çıkıyoruz", to: try #require(contacts["Mira"]))
        await model.perform { try await $0.send("Bu sabah kim geliyor?", toGroup: group) }
        await model.perform { try await $0.post("Yeni sayı bu sabah çıktı", toStadium: stadium) }
        let shown = try Snapshotter(TwoPanelLayout().typography(.bodyMedium).appLocale(.turkish).environment(model))
        defer { shown.close() }
        try await Task.sleep(for: .milliseconds(500))
        func views(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(views) }
        let field = try #require(views(shown.window).compactMap { $0 as? UITextField }.first)
        let list = try #require(views(shown.window).compactMap { $0 as? UIScrollView }.first { $0.frame.width == 320 })
        field.text = "sabah"
        field.sendActions(for: .editingChanged)
        try await Task.sleep(for: .seconds(2))
        try await shown.record("search-messages-only")
        #expect(model.listed(archived: false, matching: "sabah").isEmpty)
        #expect(Set(await model.searchMessages("sabah").map(\.scope)) == [.direct, .group, .stadium])
        #expect(list.contentSize.height > 200)
        field.text = "yok böyle bir şey"
        field.sendActions(for: .editingChanged)
        try await Task.sleep(for: .seconds(2))
        try await shown.record("search-nothing")
        #expect(list.contentSize.height > 120 && list.contentSize.height < 200)
        await model.wipe()
    }

    @Test func pinsMutesAndTheArchiveOrderTheList() async throws {
        let (model, contacts, group, stadium) = try await filled()
        let mira = try #require(contacts["Mira"]), arda = try #require(contacts["Arda"])
        #expect(Set(model.chats.map(\.id)) == Set(contacts.values).union([group, stadium]))
        let entry = try #require(model.chats.first { $0.id == mira })
        await model.pin(entry, true)
        #expect(model.chats.first?.id == mira)
        let both = model.chats.filter { [arda, group, stadium].contains($0.id) }
        await model.mute(both, true)
        #expect(model.chats.filter(\.isMuted).count == 3)
        await model.archive(both, true)
        #expect(Set(model.listed(archived: true).map(\.id)) == [arda, group, stadium])
        #expect(!model.listed(archived: false).contains { $0.id == group })
        #expect(model.listed(archived: false, matching: "HAFTA").map(\.id) == [group])
        #expect(model.listed(archived: false, matching: "MİRA").map(\.id) == [mira])
        #expect(model.listed(archived: true, matching: "mira").isEmpty)
        #expect(model.archivedCount == 3 && model.archivedUnread == 0)
        await model.archive(both, false)
        await model.mute(both, false)
        #expect(model.archivedCount == 0 && !model.chats.contains(where: \.isMuted))
        await model.pin(entry, false)
        #expect(model.attributes[mira]?.pinnedAt == nil)
        await model.wipe()
        #expect(model.attributes.isEmpty && model.profile == ChatPreferences())
    }

    @Test func onlyEqualKindsAreRemovedTogether() async throws {
        let (model, contacts, group, stadium) = try await filled()
        func chosen(_ ids: String...) -> [HomeChat] { model.chats.filter { ids.contains($0.id) } }
        let mira = try #require(contacts["Mira"]), arda = try #require(contacts["Arda"])
        #expect(HomeRemoval(chosen(mira, arda)) == .contacts)
        #expect(HomeRemoval(chosen(group)) == .groups)
        #expect(HomeRemoval(chosen(mira, group)) == nil)
        #expect(HomeRemoval(chosen(stadium)) == nil)
        #expect(HomeRemoval([]) == nil)
        await model.remove(chosen(mira, arda))
        #expect(model.snapshot.chats.map(\.nickname) == ["Selin"])
        await model.remove(chosen(group))
        #expect(model.group(group) == nil && model.stadium(stadium) != nil)
        await model.wipe()
    }

    @Test func aFoundMessageOpensItsChat() async throws {
        let (model, contacts, group, stadium) = try await filled()
        let mira = try #require(contacts["Mira"])
        _ = await model.send("Sahilde buluşalım", to: mira)
        await model.perform { try await $0.send("sahilde kahve", toGroup: group) }
        await model.perform { try await $0.post("sahilde konser", toStadium: stadium) }
        let found = await model.searchMessages("SAHİLDE")
        #expect(Set(found.map(\.chatID)) == [mira, group, stadium])
        let direct = try #require(found.first { $0.scope == .direct })
        model.open(direct)
        #expect(model.path == [.chat(mira, message: direct.message.id)])
        await model.wipe()
    }

    @Test func theStatusFollowsTheOriginalRule() async throws {
        let (model, _, _, _) = try await filled()
        let chat = try #require(model.snapshot.chats.first)
        #expect(model.presence(of: chat) == .none)
        await model.setProfile(status: .dnd, bio: "  Merhaba\n ")
        #expect(model.profile.status == "dnd" && model.profile.bio == "Merhaba")
        await model.setAvatar(picture(.systemTeal))
        #expect(model.profile.avatar != nil)
        await model.setAvatar(nil)
        #expect(model.profile.avatar == nil)
        await model.wipe()
    }

    @Test func newMessagesAreMarkedOnceAfterTheFirstLoad() async throws {
        let arrivals = MessageArrivals()
        arrivals.note(["a", "b"])
        #expect(arrivals.fresh.isEmpty)
        arrivals.note(["a", "b", "c"])
        #expect(arrivals.fresh == ["c"])
        arrivals.note(["a", "c"])
        arrivals.note(["a", "b", "c"])
        #expect(arrivals.fresh == ["c"])
        try await Task.sleep(for: .milliseconds(900))
        #expect(arrivals.fresh.isEmpty)
    }

    @Test func theScreensAreDrawn() async throws {
        let (model, contacts, group, stadium) = try await filled()
        let mira = try #require(contacts["Mira"]), arda = try #require(contacts["Arda"])
        for text in ["Yarın sabah erkenden çıkıyoruz", "Biletler bende", "https://example.org adresine bak"] { _ = await model.send(text, to: mira) }
        await model.perform { try await $0.send("Kim geliyor?", toGroup: group) }
        await model.perform { try await $0.post("Yeni sayı çıktı", toStadium: stadium) }
        let sent = await model.perform { try await $0.messages(with: mira) } ?? []
        await model.perform { try await $0.setPinned(true, message: sent[1].id, in: mira) }
        await model.perform { try await $0.setStarred(true, message: sent[0].id, in: mira) }
        await model.pin(try #require(model.chats.first { $0.id == mira }), true)
        await model.mute(model.chats.filter { $0.id == group }, true)
        await model.archive(model.chats.filter { $0.id == arda }, true)
        await model.setProfile(status: .idle, bio: "Kısa sentetik yazı")
        let wallpaper = picture(.systemIndigo)
        for dark in [true, false] {
            let theme = dark ? "-dark" : "-light"
            try await record("list" + theme, model, dark: dark) { ContactsScreen() }
            try await record("archive" + theme, model, dark: dark) { ContactsScreen(isArchive: true) }
            try await record("chat" + theme, model, dark: dark) { ConversationScreen(contactID: mira) }
            try await record("contact" + theme, model, dark: dark) { ContactScreen(contactID: mira) }
            try await record("selection" + theme, model, dark: dark) {
                VStack { HomeSelectionBar(chats: model.chats.filter { [mira, arda].contains($0.id) }) {}; Spacer() }
            }
            try await record("matches" + theme, model, dark: dark) { ScrollView { MessageMatches(query: "sa", hasChats: false) } }
            try await record("profile" + theme, model, dark: dark) {
                VStack {
                    MyProfilePanel(
                        nickname: "Synthetic", signingKey: Data(), preferences: model.profile, onSave: { _, _ in }, onAvatar: { _ in }, onClose: {}
                    )
                    Spacer()
                }
            }
        }
        await model.perform { try await $0.setWallpaper(wallpaper, in: mira) }
        try await record("chat-wallpaper", model) { ConversationScreen(contactID: mira) }
        try await record("contact-wallpaper", model) { ContactScreen(contactID: mira) }
        await model.wipe()
    }
}
