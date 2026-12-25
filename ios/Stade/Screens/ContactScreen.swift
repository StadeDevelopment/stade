import StadeKit
import StadeUI
import SwiftUI

struct ContactScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var detail: ContactDetail?
    @State private var name = ""
    @State private var renames = false
    @State private var confirmsDelete = false
    @State private var scans = false
    @State private var connects = false
    let contactID: String

    var body: some View {
        NavigationStack {
            Screen {
                if let detail { rows(detail) }
            }
            .navigationTitle(detail?.nickname ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.strings(.close)) { dismiss() }.accessibilityIdentifier("close")
                }
            }
        }
        .sheet(isPresented: $scans) {
            VerificationScreen(contactID: contactID, nickname: detail?.nickname ?? "") { Task { await reload() } }
        }
        .sheet(isPresented: $connects, onDismiss: { Task { await reload() } }) {
            ConnectScreen(contactID: contactID, nickname: detail?.nickname ?? "", known: detail?.localAddress)
        }
        .task(id: model.revision) { await reload() }
        .alert(model.strings(.rename), isPresented: $renames) {
            TextField(model.strings(.contactName), text: $name).accessibilityIdentifier("newName")
            Button(model.strings(.save)) {
                let name = name
                change { try await $0.rename(contactID, to: name) }
            }
            Button(model.strings(.cancel), role: .cancel) {}
        }
        .alert(model.strings(.deleteContact), isPresented: $confirmsDelete) {
            Button(model.strings(.deleteContact), role: .destructive, action: delete)
            Button(model.strings(.cancel), role: .cancel) {}
        } message: {
            Text(model.strings(.deleteContactBody))
        }
    }

    @ViewBuilder private func rows(_ detail: ContactDetail) -> some View {
        StadeSectionLabel(model.strings(.safetyNumber))
        Text(detail.safetyNumber)
            .font(.body.monospaced())
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .minimumScaleFactor(0.4)
            .frame(maxWidth: .infinity)
            .padding(20)
            .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: StadeRadius.large))
            .accessibilityIdentifier("safetyNumber")
        Text(model.strings(.safetyNumberNote)).font(StadeFont.bodySmall).quiet().padding(12)
        ToggleRow(
            title: model.strings(detail.isVerified ? .verified : .verify), systemImage: "checkmark.shield.fill",
            isOn: Binding { detail.isVerified } set: { value in change { try await $0.setVerified(contactID, value) } },
            position: .top, identifier: "verify"
        )
        RowButton(title: model.strings(.scanAction), systemImage: "qrcode.viewfinder", position: .bottom, identifier: "scanStadeID") {
            scans = true
        } trailing: { Chevron() }
        StadeSectionLabel(model.strings(.contactInfo))
        StadeIDRow(title: model.strings(.stadeID), stadeID: detail.id) { model.copy(detail.id) }
        StadeRow(
            title: model.strings(detail.isConnected ? .connected : detail.hasSession ? .sessionReady : .waitingForFirstConnection),
            subtitle: detail.addressCount == 0 ? model.strings(.addressesNone) : model.strings.plural(.addresses, detail.addressCount),
            systemImage: "antenna.radiowaves.left.and.right", position: .middle
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("connectionState")
        if case .ready = model.localNetwork, !detail.isConnected {
            RowButton(title: model.strings(.connectAction), systemImage: "wifi", position: .middle, identifier: "connectContact") {
                connects = true
            } trailing: { Chevron() }
        }
        RowButton(title: model.strings(.rename), systemImage: "pencil", position: .middle, identifier: "rename") {
            name = detail.nickname
            renames = true
        } trailing: { Chevron() }
        RowButton(
            title: model.strings(.deleteContact), systemImage: "trash.fill", position: .bottom,
            destructive: true, identifier: "deleteContact"
        ) { confirmsDelete = true } trailing: { EmptyView() }
    }

    private func reload() async { detail = await model.perform { try await $0.contact(contactID) } ?? nil }

    private func change(_ operation: @escaping @Sendable (StadeSession) async throws -> Void) {
        Task {
            await model.perform(operation)
            await reload()
        }
    }

    private func delete() {
        Task {
            guard await model.perform({ try await $0.removeContact(contactID) }) != nil else { return }
            dismiss()
            model.chatPath = []
        }
    }
}

struct StadeIDRow: View {
    let title: String
    let stadeID: String
    let action: () -> Void

    var body: some View {
        RowButton(
            title: title, subtitle: stadeID, systemImage: "number", position: .top, identifier: "contactStadeID", action: action
        ) {
            Image(systemName: "doc.on.doc").quiet().accessibilityHidden(true)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.25)
    }
}
