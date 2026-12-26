import StadeKit
import StadeUI
import SwiftUI

struct ConnectDialog: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var problem: AppModel.ConnectionOutcome?
    @State private var working = false
    let contactID: String
    let nickname: String
    let known: LocalAddress?
    let close: () -> Void

    var body: some View {
        MessageDialog(title: model.strings(.connectAction)) {
            VStack(alignment: .leading, spacing: 14) {
                Text(model.strings(.connectBody, nickname))
                OutlinedField(
                    title: model.strings(.connectAddress), text: $address, identifier: "peerAddress",
                    isInvalid: problem == .invalidAddress, keyboard: .numbersAndPunctuation
                )
                if let problem { ErrorText(text: model.strings(text(for: problem))) }
            }
        } actions: {
            Button(model.strings(.cancel), action: close).buttonStyle(.action(.text)).accessibilityIdentifier("cancel")
            Button(action: connect) {
                if working { ProgressView() } else { Text(model.strings(.connectStart)) }
            }
            .buttonStyle(.action())
            .disabled(working || address.allSatisfy(\.isWhitespace))
            .accessibilityIdentifier("connect")
        }
        .onAppear { if address.isEmpty, let known { address = known.shortText } }
    }

    private func connect() {
        working = true
        problem = nil
        Task {
            let outcome = await model.connect(to: address, contactID: contactID)
            working = false
            if outcome == .connected { close() } else { problem = outcome }
        }
    }

    private func text(for problem: AppModel.ConnectionOutcome) -> TextKey {
        switch problem {
        case .invalidAddress: .connectBadAddress
        case .unreachable: .connectUnreachable
        case .permissionDenied: .connectPermission
        case .differentPerson: .connectDifferent
        case .refused: .connectRefused
        case .versionMismatch: .connectVersion
        case .connected, .failed: .operationFailed
        }
    }
}
