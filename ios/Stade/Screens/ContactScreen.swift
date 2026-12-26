import StadeKit
import StadeUI
import SwiftUI

struct ContactScreen: View {
    private static let maximumName = 40

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var detail: ContactDetail?
    @State private var name = ""
    @State private var renames = false
    @State private var connects = false
    let contactID: String

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model.strings(.profile), tone: palette.primaryContainer) { model.back() }
            ScrollView {
                if let detail {
                    VStack(spacing: 0) {
                        header(detail)
                        VStack(spacing: 14) {
                            safety(detail)
                            rows(detail)
                        }
                        .padding(16)
                    }
                    .padding(.bottom, 16)
                }
            }
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(detail?.nickname ?? "")
        .dialog(isPresented: $renames) { renameDialog }
        .dialog(isPresented: $connects) {
            ConnectDialog(contactID: contactID, nickname: detail?.nickname ?? "", known: detail?.localAddress) {
                connects = false
                Task { await reload() }
            }
        }
        .task(id: model.revision) { await reload() }
    }

    private func header(_ detail: ContactDetail) -> some View {
        let presence = Presence(isConnected: detail.isConnected, wasConnected: detail.hasSession)
        return VStack(spacing: 0) {
            Avatar(name: detail.nickname, key: detail.signingKey, size: 96).padding(.bottom, 8)
            HStack(spacing: 0) {
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
                Text(detail.nickname).typography(.headlineSmall).multilineTextAlignment(.center).accessibilityIdentifier("profileName")
                Button {
                    name = detail.nickname
                    renames = true
                } label: { Image(systemName: "pencil").icon(17).opacity(0.7).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(StadePressStyle())
                    .accessibilityLabel(model.strings(.rename))
                    .accessibilityIdentifier("rename")
            }
            if presence != .unknown || detail.isVerified {
                HStack(spacing: 12) {
                    if presence != .unknown { pill(presence) }
                    if detail.isVerified {
                        HStack(spacing: 4) {
                            VerifiedMark(size: 14)
                            Text(model.strings(.verified)).typography(.labelMedium).foregroundStyle(palette.primary.color)
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        .foregroundStyle(palette.onPrimaryContainer.color)
        .padding(.top, 4)
        .padding(.horizontal, 24)
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity)
        .background(palette.primaryContainer.color, in: UnevenRoundedRectangle(bottomLeadingRadius: 28, bottomTrailingRadius: 28))
    }

    private func pill(_ presence: Presence) -> some View {
        let tone = presence == .online ? palette.online : palette.offline
        return HStack(spacing: 6) {
            Circle().fill(tone).frame(width: 8, height: 8)
            Text(model.strings(presence == .online ? .online : .offline)).typography(.labelMedium)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(tone.opacity(0.16), in: Capsule())
    }

    private func safety(_ detail: ContactDetail) -> some View {
        VStack(spacing: 0) {
            Text(model.strings(.safetyNumber)).typography(.labelMedium).foregroundStyle(palette.onSurfaceVariant.color).padding(.bottom, 10)
            VStack(spacing: 6) {
                ForEach(Self.rows(of: detail.safetyNumber), id: \.self) { row in
                    Text(row).font(.system(size: 18, weight: .medium, design: .monospaced)).kerning(1).lineLimit(1).minimumScaleFactor(0.5)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(detail.safetyNumber)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier("safetyNumber")
            Text(model.strings(.safetyNumberNote))
                .typography(.bodySmall)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .multilineTextAlignment(.center)
                .padding(.top, 12)
                .padding(.bottom, 16)
            Button(model.strings(detail.isVerified ? .markedVerified : .markVerified)) {
                change { try await $0.setVerified(contactID, true) }
            }
            .buttonStyle(.action(radius: 16, fills: true))
            .disabled(detail.isVerified)
            .accessibilityIdentifier("verify")
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 20))
    }

    static func rows(of safetyNumber: String) -> [String] {
        let digits = Array(safetyNumber.filter(\.isNumber))
        let groups = stride(from: 0, to: digits.count, by: 5).map { String(digits[$0..<min($0 + 5, digits.count)]) }
        let width = groups.count >= 4 ? (groups.count + 3) / 4 : max(groups.count, 1)
        return stride(from: 0, to: groups.count, by: width).map { groups[$0..<min($0 + width, groups.count)].joined(separator: "  ") }
    }

    private func rows(_ detail: ContactDetail) -> some View {
        VStack(spacing: 2) {
            StadeIDRow(title: model.strings(.stadeID), stadeID: detail.id) { model.copy(detail.id) }
            Row(
                title: model.strings(detail.isConnected ? .connected : detail.hasSession ? .sessionReady : .waitingForFirstConnection),
                subtitle: detail.addressCount == 0 ? model.strings(.addressesNone) : model.strings.plural(.addresses, detail.addressCount),
                systemImage: "antenna.radiowaves.left.and.right", position: canConnect(detail) ? .middle : .bottom
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("connectionState")
            if canConnect(detail) {
                RowButton(title: model.strings(.connectAction), systemImage: "wifi", position: .bottom, identifier: "connectContact") {
                    connects = true
                } trailing: { Chevron() }
            }
        }
    }

    private func canConnect(_ detail: ContactDetail) -> Bool {
        if case .ready = model.localNetwork { !detail.isConnected } else { false }
    }

    private var renameDialog: some View {
        MessageDialog(title: model.strings(.rename)) {
            VStack(alignment: .leading, spacing: 14) {
                Text(model.strings(.editNameBody))
                OutlinedField(title: model.strings(.editNameLabel), text: $name, identifier: "newName", capitalization: .words)
                    .onChange(of: name) { _, value in if value.count > Self.maximumName { name = String(value.prefix(Self.maximumName)) } }
            }
        } actions: {
            Button(model.strings(.cancel)) { renames = false }.buttonStyle(.action(.text)).accessibilityIdentifier("dialogCancel")
            Button(model.strings(.save)) {
                renames = false
                let name = name
                change { try await $0.rename(contactID, to: name) }
            }
            .buttonStyle(.action(.text))
            .disabled(name.allSatisfy(\.isWhitespace))
            .accessibilityIdentifier("dialogConfirm")
        }
    }

    private func reload() async { detail = await model.perform { try await $0.contact(contactID) } ?? nil }

    private func change(_ operation: @escaping @Sendable (StadeSession) async throws -> Void) {
        Task {
            await model.perform(operation)
            await reload()
        }
    }
}

struct StadeIDRow: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    let stadeID: String
    let action: () -> Void

    var body: some View {
        RowButton(
            title: title, subtitle: stadeID, systemImage: "number", position: .top, identifier: "contactStadeID", action: action
        ) {
            Image(systemName: "doc.on.doc").icon(18).foregroundStyle(palette.onSurfaceVariant.color).accessibilityHidden(true)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.25)
    }
}
