import StadeKit
import StadeUI
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let stadeInvitation = UTType(exportedAs: "dev.stade.invitation")
}

private struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let file: URL
    let onFinish: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in onFinish(completed) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct AddContactScreen: View {
    private struct Notice: Equatable {
        let text: String
        var isError = false
        var stays = false
    }

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var invitation = ""
    @State private var code = ""
    @State private var alias = ""
    @State private var notice: Notice?
    @State private var working = false
    @State private var importsFile = false
    @State private var shared: SharedFile?
    var isEmbedded = false

    var body: some View {
        VStack(spacing: 0) {
            if isEmbedded {
                TopBar(tone: palette.surfaceContainerHighest) { BarTitle(text: model.strings(.addContact), style: .titleMedium) } actions: { EmptyView() }
            } else {
                HStack {
                    IdentityHeader()
                    Spacer()
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 64)
                .background(palette.surfaceContainerHighest.color, ignoresSafeAreaEdges: .top)
            }
            ScrollView {
                VStack(spacing: 12) {
                    step(1, .step1Title) { share }
                    step(2, .step2Title) { accept }
                }
                .padding(16)
                .padding(.bottom, isEmbedded ? 0 : HomeActionBar.clearance)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .task(id: model.ownAddresses) { invitation = await model.makeInvitation() }
        .task(id: notice) {
            guard let notice, !notice.stays, (try? await Task.sleep(for: .seconds(8))) != nil else { return }
            self.notice = nil
        }
        .onChange(of: model.pendingInvitation, initial: true) { takePending() }
        .fileImporter(isPresented: $importsFile, allowedContentTypes: [.stadeInvitation]) { result in
            if case .success(let url) = result { model.receive(url) }
        }
        .sheet(item: $shared, onDismiss: { model.forgetBackups() }) { file in
            ShareSheet(file: file.url) { completed in
                shared = nil
                if completed { Task { if await !openWindow() { notice = Notice(text: model.strings(.inviteWindowOpenFailed), isError: true) } } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func step(_ number: Int, _ title: TextKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("\(number)")
                    .typography(.labelLarge, weight: .semibold)
                    .foregroundStyle(palette.onPrimaryContainer.color)
                    .frame(width: 28, height: 28)
                    .background(palette.primaryContainer.color, in: Circle())
                    .accessibilityHidden(true)
                Text(model.strings(title)).typography(.titleSmall).accessibilityAddTraits(.isHeader)
            }
            .padding(.bottom, 12)
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 20))
    }

    private var isShareable: Bool { model.onionAddress != nil && !invitation.isEmpty }

    @ViewBuilder private var share: some View {
        quiet(.step1Body, .bodySmall)
        if model.onionAddress == nil {
            Text(model.strings(.inviteNotReady))
                .typography(.labelSmall)
                .foregroundStyle(palette.error.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                .accessibilityIdentifier("inviteAddressNote")
        }
        Button(model.strings(.shareInviteFile)) {
            Task { shared = await model.shareInvitation(invitation).map(SharedFile.init) }
        }
        .buttonStyle(.action(.tonal, radius: 16, fills: true))
        .disabled(!isShareable)
        .padding(.top, 12)
        .accessibilityIdentifier("shareInvite")
        Button(action: copy) { Label { Text(model.strings(.copyInvite, "\(invitation.count)")) } icon: { Icon(.contentCopy, size: 18) } }
            .buttonStyle(.action(.tonal, radius: 16, fills: true))
            .disabled(!isShareable)
            .padding(.vertical, 8)
            .accessibilityIdentifier("copyInvite")
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            window(Int(Double(model.snapshot.settings.invitationsOpenUntil) / 1000 - timeline.date.timeIntervalSince1970))
        }
    }

    @ViewBuilder private func window(_ remaining: Int) -> some View {
        if remaining > 0 {
            HStack(spacing: 8) {
                Text(model.strings(.inviteWindowOpen, remaining / 3600, remaining % 3600 / 60))
                    .typography(.labelSmall)
                    .foregroundStyle(palette.primary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("inviteWindow")
                Button(model.strings(.inviteWindowClose), action: closeWindow)
                    .buttonStyle(.action(.text))
                    .accessibilityIdentifier("closeInviteWindow")
            }
        } else {
            quiet(.inviteWindowClosed, .labelSmall).accessibilityIdentifier("inviteWindow")
        }
    }

    @ViewBuilder private var accept: some View {
        OutlinedField(
            title: model.strings(.inviteCodeTitle), placeholder: "STADE2-…", text: $code, identifier: "inviteCode",
            height: 120, isMultiline: true, capitalization: .characters
        ) {
            PasteButton(payloadType: String.self) { values in
                let pasted = values.first ?? ""
                Task { @MainActor in
                    code = pasted
                    notice = nil
                }
            }
            .labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .tint(palette.primary.color)
            .padding(.top, 8)
        }
        Text(model.strings(.inviteCharacters, "\(code.count { $0.isASCII && ($0.isLetter || $0.isNumber) })"))
            .typography(.bodySmall)
            .foregroundStyle(palette.onSurfaceVariant.color)
            .padding(.horizontal, 16)
            .padding(.top, 4)
        quiet(.inviteImportHint, .labelSmall).padding(.top, 4)
        Button { importsFile = true } label: { Label { Text(model.strings(.importInviteFile)) } icon: { Icon(.description, size: 18) } }
            .buttonStyle(.action(.tonal, radius: 16, fills: true))
            .padding(.vertical, 8)
            .accessibilityIdentifier("importInvite")
        OutlinedField(title: model.strings(.contactName), text: $alias, identifier: "contactAlias", capitalization: .words)
        Button(model.strings(.acceptInvite), action: submit)
            .buttonStyle(.action(.tonal, radius: 16, fills: true))
            .disabled(working || code.allSatisfy(\.isWhitespace) || alias.allSatisfy(\.isWhitespace))
            .padding(.top, 12)
            .accessibilityIdentifier("acceptInvite")
        if let notice {
            Text(notice.text)
                .typography(.labelMedium)
                .foregroundStyle(palette.primary.color)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                .accessibilityLabel(notice.text.replacingOccurrences(of: "✓ ", with: ""))
                .accessibilityIdentifier(notice.isError ? "error" : "notice")
        }
    }

    private func quiet(_ key: TextKey, _ style: TypeStyle) -> some View {
        Text(model.strings(key))
            .typography(style)
            .foregroundStyle(palette.onSurfaceVariant.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func openWindow() async -> Bool { await model.perform { try await $0.openInvitationWindow() } != nil }

    private func copy() {
        Task {
            guard await openWindow() else {
                notice = Notice(text: model.strings(.inviteWindowOpenFailed), isError: true)
                return
            }
            model.copy(invitation)
            notice = Notice(text: model.strings(.inviteCopied, "\(invitation.count)"))
        }
    }

    private func closeWindow() {
        Task {
            let closed = await model.perform { try await $0.closeInvitationWindow() } != nil
            notice = Notice(text: model.strings(closed ? .inviteWindowClosedNow : .inviteWindowCloseFailed), isError: !closed)
        }
    }

    private func takePending() {
        switch model.takePendingInvitation() {
        case .code(let text):
            code = text
            notice = Notice(text: model.strings(.inviteOpened), stays: true)
        case .invalid: notice = Notice(text: model.strings(.inviteBadFile), isError: true)
        case nil: break
        }
    }

    private func submit() {
        guard !working else { return }
        working = true
        let entered = code.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let result = await model.accept(entered, alias: alias)
            working = false
            switch result {
            case .added(let name): finish(model.strings(.inviteAccepted, name))
            case .updated(let name): finish(model.strings(.inviteUpdated, name))
            case .refused(let failure): notice = Notice(text: text(for: failure, entered), isError: true)
            case .differentKeys: notice = Notice(text: model.strings(.inviteDifferentKeys), isError: true)
            case .failed: notice = Notice(text: model.strings(.operationFailed), isError: true)
            }
        }
    }

    private func finish(_ text: String) {
        code = ""
        alias = ""
        notice = Notice(text: text, stays: true)
    }

    private func text(for failure: AcceptFailure, _ entered: String) -> String {
        guard case .invalid(let reason) = failure else { return model.strings(.inviteOwn) }
        return switch reason {
        case .missingPrefix: model.strings(.inviteMissingPrefix, String(entered.prefix(8)))
        case .stadeIDInstead: model.strings(.inviteIsStadeID)
        case .tooShort: model.strings(.inviteIncomplete)
        case .badVersion: model.strings(.inviteBadVersion)
        case .badMagic, .badNickname, .badAddresses: model.strings(.inviteDamaged)
        case .classicalSignature, .postQuantumSignature: model.strings(.inviteBadSignature)
        case .trailingBytes: model.strings(.inviteTooLong)
        }
    }
}
