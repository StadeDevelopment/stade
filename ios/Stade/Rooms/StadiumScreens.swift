import StadeKit
import StadeUI
import SwiftUI

struct StadiumInfoScreen: View {
    private static let aboutLimit = 300

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var about = ""
    @State private var saved = 0
    @State private var showsSaved = false
    let stadiumID: String

    var body: some View {
        let stadium = model.stadium(stadiumID)
        VStack(spacing: 0) {
            TopBar(strings(.stadiumInfoTitle), tone: palette.primaryContainer) { model.back() }
            ScrollView {
                if let stadium {
                    header(stadium)
                    VStack(spacing: 12) {
                        VStack(spacing: 0) {
                            fact(.groups, strings(.stadiumSubscriberCount, stadium.subscriberCount)).accessibilityIdentifier("subscribers")
                            fact(.calendarMonth, "\(strings(.stadiumCreatedLabel)): \(ChatClock.exact(stadium.createdAt))")
                        }
                        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 20))
                        aboutCard(stadium)
                    }
                    .padding(16)
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(strings(.stadiumInfoTitle))
        .onChange(of: stadium?.about, initial: true) { _, text in about = text ?? "" }
        .onChange(of: about) { _, text in
            if text.utf16.count > Self.aboutLimit { about = String(decoding: text.utf16.prefix(Self.aboutLimit), as: UTF16.self) }
        }
        .task(id: saved) {
            guard saved > 0, (try? await Task.sleep(for: .milliseconds(1800))) != nil else { return }
            showsSaved = false
        }
        .task { _ = await model.room { try await $0.refreshSubscriberCount(ofStadium: stadiumID) } }
        .closes(room: stadiumID, exists: stadium != nil)
    }

    private func header(_ stadium: StadiumSummary) -> some View {
        VStack(spacing: 0) {
            Avatar(stadium: stadium, size: 92).padding(.bottom, 14)
            Text(stadium.name).typography(.headlineSmall).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            HStack(spacing: 5) {
                Icon(.verified, size: 14).opacity(0.7).accessibilityHidden(true)
                Text(strings(stadium.isOwner ? .stadiumRoleOwner : .stadiumRoleSubscriber)).typography(.labelMedium).opacity(0.75)
            }
            .padding(.top, 6)
        }
        .foregroundStyle(palette.onPrimaryContainer.color)
        .padding(.top, 4)
        .padding(.horizontal, 24)
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity)
        .background(palette.primaryContainer.color, in: UnevenRoundedRectangle(bottomLeadingRadius: 28, bottomTrailingRadius: 28))
    }

    private func fact(_ icon: StadeIcon, _ text: String) -> some View {
        HStack(spacing: 14) {
            Icon(icon, size: 24).foregroundStyle(palette.primary.color).accessibilityHidden(true)
            Text(text).typography(.bodyMedium).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func aboutCard(_ stadium: StadiumSummary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(strings(.profileAboutSection))
                .typography(.labelMedium)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .padding(.bottom, 10)
            if stadium.isOwner { editor(stadium) } else {
                let isEmpty = stadium.about.allSatisfy(\.isWhitespace)
                Text(isEmpty ? strings(.stadiumAboutEmpty) : stadium.about)
                    .typography(.bodyMedium)
                    .foregroundStyle(isEmpty ? palette.onSurfaceVariant.color : palette.onBackground.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("stadiumAbout")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 20))
    }

    @ViewBuilder private func editor(_ stadium: StadiumSummary) -> some View {
        let next = about.trimmingCharacters(in: .whitespacesAndNewlines)
        OutlinedField(
            title: strings(.stadiumAboutPlaceholder), text: $about, identifier: "stadiumAbout", height: 104, isMultiline: true,
            lines: 1...8, capitalization: .sentences
        ) { EmptyView() }
        Text("\(about.utf16.count)/\(Self.aboutLimit)")
            .typography(.labelSmall)
            .foregroundStyle(palette.onSurfaceVariant.color)
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        Text(strings(.stadiumAboutOwnerHint))
            .typography(.bodySmall)
            .foregroundStyle(palette.onSurfaceVariant.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
            .padding(.bottom, 12)
        Button(strings(showsSaved ? .stadiumAboutSaved : .saveAction)) {
            Task {
                guard await model.perform({ try await $0.setAbout(next, ofStadium: stadiumID) }) != nil else { return }
                about = model.stadium(stadiumID)?.about ?? next
                showsSaved = true
                saved += 1
            }
        }
        .buttonStyle(.action(.tonal, radius: 16, fills: true))
        .disabled(next == stadium.about)
        .accessibilityIdentifier("saveAbout")
    }
}

struct ManageStadiumScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var name = ""
    @State private var status: String?
    @State private var confirms = false
    let stadiumID: String

    var body: some View {
        let stadium = model.stadium(stadiumID)
        VStack(spacing: 0) {
            TopBar(strings(.manageStadiumTitle), tone: palette.primaryContainer) { model.back() }
            ScrollView {
                if let stadium, stadium.isOwner { form(stadium) }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(strings(.manageStadiumTitle))
        .onChange(of: stadium?.name, initial: true) { _, text in name = text ?? "" }
        .dialog(isPresented: $confirms) {
            MessageDialog(title: strings(.deleteStadiumConfirmTitle)) { Text(strings(.deleteStadiumConfirmBody)) } actions: {
                Button(strings(.cancel)) { confirms = false }.buttonStyle(.action(.text)).accessibilityIdentifier("dialogCancel")
                Button(strings(.deleteStadiumAction)) {
                    confirms = false
                    Task { await model.deleteStadium(stadiumID) }
                }
                .buttonStyle(.action(.text))
                .accessibilityIdentifier("dialogConfirm")
            }
        }
        .closes(room: stadiumID, exists: stadium != nil)
    }

    private func form(_ stadium: StadiumSummary) -> some View {
        let next = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Icon(.groups, size: 24).foregroundStyle(palette.primary.color).accessibilityHidden(true)
                Text(strings(.stadiumSubscriberCount, stadium.subscriberCount)).typography(.titleMedium)
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 20))
            OutlinedField(title: strings(.stadiumNameLabel), text: $name, identifier: "stadiumName", capitalization: .sentences)
            Button(strings(.saveAction)) {
                Task {
                    guard await model.perform({ try await $0.renameStadium(stadiumID, to: next) }) != nil else { return }
                    status = strings(.stadiumRenamed)
                }
            }
            .buttonStyle(.action(.tonal, radius: 16, fills: true))
            .disabled(next.isEmpty || next == stadium.name)
            .accessibilityIdentifier("renameStadium")
            if let status {
                Text(status).typography(.labelMedium).foregroundStyle(palette.primary.color).accessibilityIdentifier("notice")
            }
            Button(strings(.deleteStadiumAction)) { confirms = true }
                .buttonStyle(.action(.destructiveOutline, radius: 16, fills: true))
                .padding(.top, 24)
                .accessibilityIdentifier("deleteStadium")
        }
        .padding(16)
    }
}

struct StadiumInviteDialog: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.appStrings) private var strings
    @State private var status: String?
    @State private var picks = false
    @State private var members = Set<String>()
    @State private var shared: SharedText?
    let stadium: StadiumSummary
    let onClose: () -> Void

    private struct SharedText: Identifiable {
        let id = UUID()
        let text: String
    }

    var body: some View {
        if picks {
            ContactPicker(
                title: strings(.sendInviteToContactAction), action: strings(.sendAction), excluded: members, onCancel: { picks = false }
            ) { chosen in
                Task {
                    let addresses = model.ownAddresses
                    let sent = await model.room { try await $0.invite(chosen, toStadium: stadium.id, addresses: addresses) }
                    if show(sent) == nil { picks = false } else { onClose() }
                }
            }
        } else { choices }
    }

    private var choices: some View {
        MessageDialog(title: strings(.stadiumInviteDialogTitle)) {
            VStack(alignment: .leading, spacing: 10) {
                choice(.contentCopy, .copyStadiumInviteAction, "copyStadiumInvite") {
                    guard let code = await invitation() else { return }
                    model.copy(code)
                    status = strings(.inviteCodeCopied, code.count)
                }
                choice(.share, .shareInviteAction, "shareStadiumInvite") {
                    shared = await invitation().map { SharedText(text: $0) }
                }
                choice(.personAdd, .sendInviteToContactAction, "sendStadiumInvite") {
                    members = await model.perform { try await $0.subscribers(ofStadium: stadium.id) } ?? []
                    picks = true
                }
                if let status {
                    Text(status).typography(.labelMedium).foregroundStyle(palette.primary.color).accessibilityIdentifier("notice")
                }
            }
        } actions: {
            Button(strings(.closeAction), action: onClose).buttonStyle(.action(.text)).accessibilityIdentifier("dialogClose")
        }
        .sheet(item: $shared) { item in
            ShareSheet(items: [item.text]) { _ in shared = nil }.presentationDetents([.medium, .large])
        }
    }

    private func choice(_ icon: StadeIcon, _ title: AppText, _ identifier: String, action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: { Label { Text(strings(title)) } icon: { Icon(icon, size: 18) } }
            .buttonStyle(.action(.tonal, fills: true))
            .accessibilityIdentifier(identifier)
    }

    private func invitation() async -> String? {
        let addresses = model.ownAddresses
        return show(await model.room { try await $0.stadiumInvitation(stadium.id, addresses: addresses) })
    }

    private func show<Value>(_ result: Result<Value, RoomFailure>?) -> Value? {
        switch result {
        case .success(let value): return value
        case .failure(.noAddress): status = strings(.inviteNotReadyForRemote)
        default: status = strings(.stadiumAdmissionOpenFailed)
        }
        return nil
    }
}

struct OfficialStadiumQuestion: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.appStrings) private var strings
    @State private var asks = false

    func body(content: Content) -> some View {
        content
            .task(id: model.restoredWithoutOnion) { if !model.restoredWithoutOnion { await check() } }
            .dialog(isPresented: $asks, dismissable: false) {
                MessageDialog(title: strings(.officialStadiumPromptTitle)) { Text(strings(.officialStadiumPromptBody)) } actions: {
                    Button(strings(.officialStadiumSkipAction)) { choose(false) }
                        .buttonStyle(.action(.text))
                        .accessibilityIdentifier("skipOfficialStadium")
                    Button(strings(.officialStadiumJoinAction)) { choose(true) }
                        .buttonStyle(.action(.text))
                        .accessibilityIdentifier("joinOfficialStadium")
                }
            }
    }

    private func check() async {
        guard let choice = await model.perform({ try await $0.officialStadiumChoice() }) else { return }
        if choice == nil { asks = true } else { _ = await model.room { try await $0.joinOfficialStadiumIfNeeded() } }
    }

    private func choose(_ joins: Bool) {
        asks = false
        Task { _ = await model.room { try await $0.chooseOfficialStadium(joins) } }
    }
}
