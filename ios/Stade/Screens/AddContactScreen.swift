import CoreImage.CIFilterBuiltins
import StadeKit
import StadeUI
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let stadeInvitation = UTType(exportedAs: "dev.stade.invitation")
}

struct SharedInvitation: Transferable {
    let code: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .stadeInvitation) { Data($0.code.utf8) }
            .suggestedFileName("invite." + InvitationFile.fileExtension)
    }
}

struct AddContactScreen: View {
    private struct Notice: Equatable {
        let text: String
        let isError: Bool
    }

    @Environment(AppModel.self) private var model
    @State private var invitation = ""
    @State private var code = ""
    @State private var alias = ""
    @State private var notice: Notice?
    @State private var working = false
    @State private var importsFile = false

    var body: some View {
        NavigationStack {
            Screen {
                if let identity = model.snapshot.identity { own(identity) }
                accept
            }
            .navigationTitle(model.strings(.tabAdd))
        }
        .task(id: model.ownAddresses) { invitation = await model.makeInvitation() }
        .onChange(of: model.pendingInvitation, initial: true) { takePending() }
        .fileImporter(isPresented: $importsFile, allowedContentTypes: [.stadeInvitation]) { result in
            if case .success(let url) = result { model.receive(url) }
        }
    }

    @ViewBuilder private func own(_ identity: IdentitySummary) -> some View {
        StadeSectionLabel(model.strings(.myIdentity))
        VStack(spacing: 12) {
            StadeIDCode(stadeID: identity.stadeID, label: model.strings(.qrLabel))
            Text(identity.nickname).font(StadeFont.titleLarge)
            Text(identity.stadeID)
                .font(.body.monospaced().weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .accessibilityIdentifier("ownStadeID")
            Text(model.strings(.qrCaption)).font(StadeFont.bodySmall).quiet().multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: StadeRadius.large))
        RowButton(title: model.strings(.copyStadeID), systemImage: "number", position: .top, identifier: "copyStadeID") {
            model.copy(identity.stadeID)
        } trailing: { EmptyView() }
        StadeRow(title: model.strings(.fingerprint), subtitle: identity.fingerprint, systemImage: "key.fill", position: .bottom)

        StadeSectionLabel(model.strings(.inviteCodeTitle))
        RowButton(title: model.strings(.copyInvite), systemImage: "doc.on.doc", position: .top, identifier: "copyInvite") {
            model.copy(invitation)
        } trailing: { EmptyView() }
        .disabled(invitation.isEmpty)
        ShareLink(item: SharedInvitation(code: invitation), preview: SharePreview(model.strings(.inviteCodeTitle))) {
            StadeRow(title: model.strings(.shareInviteFile), systemImage: "square.and.arrow.up", position: .bottom)
        }
        .buttonStyle(StadePressStyle())
        .disabled(invitation.isEmpty)
        .accessibilityIdentifier("shareInvite")
        VStack(alignment: .leading, spacing: 6) {
            if !invitation.isEmpty { Text(model.strings(.inviteLongNote, invitation.utf8.count)) }
            Text(model.strings(model.onionAddress != nil ? .inviteTorAddress : model.localAddresses.isEmpty ? .inviteNoAddress : .inviteLocalAddress))
                .accessibilityIdentifier("inviteAddressNote")
        }
        .font(StadeFont.bodySmall)
        .quiet()
        .padding(12)
        if model.onionAddress != nil || !model.localAddresses.isEmpty {
            TimelineView(.periodic(from: .now, by: 30)) { timeline in
                let remaining = Int(Double(model.snapshot.settings.invitationsOpenUntil) / 1000 - timeline.date.timeIntervalSince1970)
                ToggleRow(
                    title: model.strings(.inviteWindow),
                    subtitle: remaining > 0
                        ? model.strings(.inviteWindowOpen, model.strings.remaining(remaining)) : model.strings(.inviteWindowClosed),
                    systemImage: "door.left.hand.open",
                    isOn: Binding { remaining > 0 } set: { open in
                        Task { await model.perform { open ? try await $0.openInvitationWindow() : try await $0.closeInvitationWindow() } }
                    },
                    identifier: "inviteWindow"
                )
            }
        }
    }

    @ViewBuilder private var accept: some View {
        StadeSectionLabel(model.strings(.addContact))
        VStack(alignment: .leading, spacing: 12) {
            FieldText(title: model.strings(.pasteInvite), text: $code, identifier: "inviteCode", capitalization: .characters)
            FieldText(title: model.strings(.contactName), text: $alias, identifier: "contactAlias", capitalization: .words)
            Text(model.strings(.contactNameHint)).font(StadeFont.bodySmall).quiet()
            if let notice {
                if notice.isError {
                    ErrorText(text: notice.text)
                } else {
                    Label(notice.text, systemImage: "checkmark.circle.fill").accessibilityIdentifier("notice")
                }
            }
            HStack {
                PasteButton(payloadType: String.self) { values in
                    let pasted = values.first ?? ""
                    Task { @MainActor in
                        code = pasted
                        notice = nil
                    }
                }
                .buttonBorderShape(.capsule)
                Spacer()
                Button { importsFile = true } label: { Label(model.strings(.importInviteFile), systemImage: "folder").tapArea() }
                    .accessibilityIdentifier("importInvite")
            }
            Button(model.strings(.acceptInvite), action: submit)
                .buttonStyle(StadeFilledButtonStyle())
                .disabled(working || code.allSatisfy(\.isWhitespace))
                .accessibilityIdentifier("acceptInvite")
        }
    }

    private func takePending() {
        switch model.takePendingInvitation() {
        case .code(let text):
            code = text
            notice = Notice(text: model.strings(.inviteOpened), isError: false)
        case .invalid: notice = Notice(text: model.strings(.inviteBadFile), isError: true)
        case nil: break
        }
    }

    private func submit() {
        guard !working else { return }
        working = true
        Task {
            let result = await model.accept(code, alias: alias)
            working = false
            switch result {
            case .added(let name): finish(model.strings(.inviteAccepted, name))
            case .updated(let name): finish(model.strings(.inviteUpdated, name))
            case .refused(let failure): notice = Notice(text: model.strings(text(for: failure)), isError: true)
            case .differentKeys: notice = Notice(text: model.strings(.inviteDifferentKeys), isError: true)
            case .failed: notice = Notice(text: model.strings(.operationFailed), isError: true)
            }
        }
    }

    private func finish(_ text: String) {
        code = ""
        alias = ""
        notice = Notice(text: text, isError: false)
    }

    private func text(for failure: AcceptFailure) -> TextKey {
        guard case .invalid(let reason) = failure else { return .inviteOwn }
        return switch reason {
        case .missingPrefix: .inviteMissingPrefix
        case .stadeIDInstead: .inviteIsStadeID
        case .tooShort: .inviteIncomplete
        case .badVersion: .inviteBadVersion
        case .badMagic, .badNickname, .badAddresses: .inviteDamaged
        case .classicalSignature, .postQuantumSignature: .inviteBadSignature
        case .trailingBytes: .inviteTooLong
        }
    }
}

struct StadeIDCode: View {
    @State private var image: UIImage?
    let stadeID: String
    let label: String

    var body: some View {
        ZStack {
            Color.white
            if let image { Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(12) }
        }
        .frame(width: 180, height: 180)
        .clipShape(RoundedRectangle(cornerRadius: StadeRadius.medium))
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("identityCode")
        .task(id: stadeID) { image = Self.render(stadeID) }
    }

    static func render(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, let rendered = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: rendered)
    }
}
