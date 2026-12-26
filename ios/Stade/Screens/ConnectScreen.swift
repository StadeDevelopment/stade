import StadeKit
import StadeUI
import SwiftUI

struct ConnectScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var problem: AppModel.ConnectionOutcome?
    @State private var working = false
    let contactID: String
    let nickname: String
    let known: LocalAddress?

    var body: some View {
        NavigationStack {
            Screen {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.strings(.connectBody, nickname)).quiet()
                    FieldText(
                        title: model.strings(.connectAddress), text: $address, identifier: "peerAddress",
                        keyboard: .numbersAndPunctuation, isInvalid: problem == .invalidAddress
                    )
                    if let problem { ErrorText(text: model.strings(text(for: problem))) }
                    Button(action: connect) {
                        if working { ProgressView().tint(.gray) } else { Text(model.strings(.connectStart)) }
                    }
                    .buttonStyle(StadeFilledButtonStyle())
                    .disabled(working || address.allSatisfy(\.isWhitespace))
                    .accessibilityIdentifier("connect")
                }
                .padding(.top, 12)
            }
            .navigationTitle(model.strings(.connectAction))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.strings(.cancel)) { dismiss() }.accessibilityIdentifier("cancel")
                }
            }
        }
        .onAppear { if address.isEmpty, let known { address = known.shortText } }
    }

    private func connect() {
        working = true
        problem = nil
        Task {
            let outcome = await model.connect(to: address, contactID: contactID)
            working = false
            if outcome == .connected { dismiss() } else { problem = outcome }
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
