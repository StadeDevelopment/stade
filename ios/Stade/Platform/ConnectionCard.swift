import StadeKit
import StadeUI
import SwiftUI

struct ConnectionCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var showsDetails = false
    let contactID: String
    @Binding var notice: ChatNotice?
    var isLast = true

    var body: some View {
        let radius: CGFloat = isLast ? 12 : 0
        Button { showsDetails = true } label: {
            HStack(spacing: 8) {
                Circle().fill(palette.error.color).frame(width: 8, height: 8)
                Text(model.strings(.connectionFailed)).typography(.labelLarge).frame(maxWidth: .infinity, alignment: .leading)
                Icon(.chevronRight, size: 20).foregroundStyle(palette.onSurfaceVariant.color)
            }
            .foregroundStyle(palette.onBackground.color)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(palette.surfaceContainerHigh.color, in: UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius))
            .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(model.strings(.connectionFailed))
        .accessibilityHint(model.strings(.viewDetailsAction))
        .accessibilityIdentifier("connectionCard")
        .dialog(isPresented: $showsDetails) {
            ConnectionDetails(contactID: contactID, close: { showsDetails = false }) { text, kind in
                showsDetails = false
                notice = ChatNotice(text: text, kind: kind)
            }
        }
    }
}

private struct ConnectionDetails: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var addresses = [String]()
    @State private var code = ""
    @State private var confirmsClear = false
    let contactID: String
    let close: () -> Void
    let report: (String, ChatNotice.Kind) -> Void

    var body: some View {
        DialogCard {
            if confirmsClear { clearing } else { details }
        }
        .task { await load() }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Circle().fill(palette.error.color).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(model.strings(.connectionFailed)).typography(.titleMedium).accessibilityAddTraits(.isHeader)
            }
            .padding(.bottom, 14)
            if addresses.isEmpty { quiet(.noConnectionInfo, .bodySmall) } else {
                quiet(.connectionChannels, .labelSmall).padding(.bottom, 4)
                ForEach(Array(addresses.enumerated()), id: \.element) { index, address in channel(index + 1, address) }
                quiet(.connectionDelayNote, .labelSmall).padding(.top, 6)
            }
            Button(model.strings(.retryConnection)) {
                Task { await model.retryConnection(contactID) }
                report(model.strings(.retryingConnection), .info)
            }
            .buttonStyle(.action(.outlined, fills: true))
            .padding(.vertical, 10)
            .accessibilityIdentifier("retryConnection")
            OutlinedField(
                title: model.strings(.newInviteCodeLabel), placeholder: "STADE2-…", text: $code, identifier: "newInviteCode",
                isMultiline: true, capitalization: .characters
            ) { EmptyView() }
            HStack(spacing: 8) {
                Button(model.strings(.applyInviteCode), action: apply)
                    .buttonStyle(.action(.outlined, fills: true))
                    .disabled(code.allSatisfy(\.isWhitespace))
                    .accessibilityIdentifier("applyInviteCode")
                Button(model.strings(.clearAddresses)) { confirmsClear = true }
                    .buttonStyle(.action(.outlined))
                    .disabled(addresses.isEmpty)
                    .accessibilityIdentifier("clearAddresses")
            }
            .padding(.top, 8)
            Button(model.strings(.closeAction), action: close)
                .buttonStyle(.action(.text))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 4)
                .accessibilityIdentifier("closeConnectionDetails")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var clearing: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(model.strings(.clearAddressesConfirmTitle)).typography(.headlineSmall).accessibilityAddTraits(.isHeader)
            quiet(.clearAddressesConfirmBody, .bodyMedium)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(model.strings(.cancel)) { confirmsClear = false }.buttonStyle(.action(.text))
                Button(model.strings(.clearAddresses)) {
                    Task {
                        guard await model.clearAddresses(of: contactID) else { return }
                        report(model.strings(.addressesCleared), .info)
                    }
                }
                .buttonStyle(.action(.text))
                .accessibilityIdentifier("confirmClearAddresses")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func channel(_ number: Int, _ address: String) -> some View {
        let state = state(of: address)
        return HStack(alignment: .top, spacing: 8) {
            Text(state.mark).typography(.bodySmall).foregroundStyle(state.tone).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.strings(.channelLabel, "\(number)", model.masked(address))).typography(.bodySmall)
                Text(model.strings(state.label)).typography(.labelSmall).foregroundStyle(state.tone)
            }
        }
        .padding(.vertical, 1)
        .accessibilityElement(children: .combine)
    }

    private func state(of address: String) -> (mark: String, label: TextKey, tone: Color) {
        switch model.dials.attempts[contactID]?[address]?.status {
        case .trying: ("…", .trying, palette.onSurfaceVariant.color)
        case .verifying: ("•", .channelReadyVerifying, palette.tertiary.color)
        case .connected: ("✓", .connectedLabel, palette.online)
        case .unreachable: ("✗", .unreachable, palette.error.color)
        case .refused: ("✗", .handshakeFailed, palette.error.color)
        case nil: ("·", .notYetTried, palette.onSurfaceVariant.color)
        }
    }

    private func quiet(_ key: TextKey, _ style: TypeStyle) -> some View {
        Text(model.strings(key))
            .typography(style)
            .foregroundStyle(palette.onSurfaceVariant.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func load() async { addresses = (try? await model.session?.addresses(of: contactID)) ?? [] }

    private func apply() {
        let entered = code
        Task {
            switch await model.updateAddresses(of: contactID, from: entered) {
            case .updated: report(model.strings(.connectionInfoUpdated), .success)
            case .invalidInvitation: report(model.strings(.invalidInvite), .error)
            case .differentPerson: report(model.strings(.inviteBelongsToDifferent), .error)
            case .noAddress: report(model.strings(.noConnectionInInvite), .error)
            case nil: report(model.strings(.operationFailed), .error)
            }
        }
    }
}

extension AppModel {
    func masked(_ address: String) -> String {
        if address.hasPrefix("tor://") {
            let host = address.dropFirst("tor://".count).prefix { $0 != ":" }
            return strings(.addrRemoteNetwork, host.first.map(String.init) ?? "?", host.last.map(String.init) ?? "?")
        }
        return strings(address.hasPrefix("lan://") ? .addrLocalNetwork : .addrNetwork)
    }

    func updateAddresses(of contactID: String, from code: String) async -> AddressUpdate? {
        let update = await perform { try await $0.updateAddresses(of: contactID, from: code) }
        if update == .updated { await retryConnection(contactID) }
        return update
    }

    func clearAddresses(of contactID: String) async -> Bool {
        guard await perform({ try await $0.clearAddresses(of: contactID) }) != nil else { return false }
        dials.clear(contactID)
        return true
    }
}
