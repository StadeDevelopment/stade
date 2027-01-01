import StadeKit
import StadeUI
import SwiftUI

struct IncomingInvites: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.dialog(isPresented: Binding {
            model.pendingInvitation != nil && !(model.tab == .add && model.creation == .contact && model.path.isEmpty)
        } set: { if !$0 { close() } }) {
            if let pending = model.pendingInvitation { IncomingInviteDialog(pending: pending, close: close) }
        }
    }

    private func close() { _ = model.takePendingInvitation() }
}

struct IncomingInviteDialog: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var name: String
    @State private var isConfirmed = false
    @State private var isWorking = false
    @State private var isDone = false
    @State private var hasTimedOut = false
    @State private var status: String?
    @State private var progress: InviteProgress?
    private let code: String
    private let invitation: Invitation?
    private let close: () -> Void

    init(pending: AppModel.PendingInvitation, close: @escaping () -> Void) {
        if case .code(let code) = pending { self.code = code } else { code = "" }
        invitation = try? Invitation.parse(code).get()
        _name = State(initialValue: invitation?.nickname ?? "")
        self.close = close
    }

    var body: some View {
        MessageDialog(title: model.strings(.addContactDialogTitle)) {
            VStack(alignment: .leading, spacing: 10) {
                if let invitation { details(invitation) } else {
                    Text(model.strings(.invalidInvite)).foregroundStyle(palette.error.color).accessibilityIdentifier("error")
                }
                if let progress { DialLines(progress: progress) }
                if let status {
                    Text(status).typography(.labelMedium).foregroundStyle(palette.primary.color).accessibilityIdentifier("notice")
                }
                if hasTimedOut {
                    Text(model.strings(.connectionTimeout)).typography(.labelMedium).foregroundStyle(palette.error.color)
                }
            }
        } actions: {
            if invitation != nil, !isDone {
                Button(model.strings(.notNowAction), action: close).buttonStyle(.action(.text)).accessibilityIdentifier("incomingNotNow")
                Button(model.strings(.addAction), action: add)
                    .buttonStyle(.action(.text))
                    .disabled(!isConfirmed || isWorking || name.allSatisfy(\.isWhitespace))
                    .accessibilityIdentifier("incomingAdd")
            } else {
                Button(model.strings(.understood), action: close).buttonStyle(.action(.text)).accessibilityIdentifier("incomingClose")
            }
        }
        .modifier(FollowsInvite(progress: $progress) { _ in close() } onTimeout: { hasTimedOut = true })
    }

    @ViewBuilder private func details(_ invitation: Invitation) -> some View {
        Text(model.strings(.incomingInviteMessage))
        VStack(alignment: .leading, spacing: 4) {
            Text(invitation.nickname.isEmpty ? invitation.stadeID : invitation.nickname)
                .typography(.titleSmall)
                .foregroundStyle(palette.onBackground.color)
            Text(invitation.stadeID).typography(.labelSmall).accessibilityIdentifier("incomingStadeID")
        }
        OutlinedField(title: model.strings(.contactNameLabel), text: $name, identifier: "incomingName", capitalization: .words)
            .disabled(isDone)
        if !isDone {
            Button { isConfirmed.toggle() } label: {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(isConfirmed ? palette.primary.color : .clear)
                        .strokeBorder(isConfirmed ? palette.primary.color : palette.onSurfaceVariant.color, lineWidth: 2)
                        .overlay { if isConfirmed { Icon(.check, size: 14).foregroundStyle(palette.onPrimary.color) } }
                        .frame(width: 18, height: 18)
                    Text(model.strings(.confirmAddCheckbox)).typography(.bodySmall).multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isConfirmed ? .isSelected : [])
            .accessibilityIdentifier("incomingConfirm")
            if !invitation.addresses.isEmpty, invitation.addresses.allSatisfy({ !$0.hasPrefix("tor://") }) {
                Text(model.strings(.inviteLanOnlyWarning)).typography(.labelSmall).foregroundStyle(palette.error.color)
            }
        }
    }

    private func add() {
        isWorking = true
        status = nil
        Task {
            switch await model.answerInvitation(code, alias: name) {
            case .joining(let started):
                isDone = true
                progress = started
            case .waiting(let text):
                isDone = true
                status = text
            case .known(let text), .refused(let text): status = text
            }
            isWorking = false
        }
    }
}
