import StadeKit
import StadeUI
import SwiftUI

struct OpenedBackup {
    let file: URL
    let passphrase: String
}

extension BackupFailure {
    var text: TextKey {
        switch self {
        case .weakPassphrase: .backupPassphraseShort
        case .notABackup: .backupNotABackup
        case .otherPlatform: .backupOtherPlatform
        case .newerVersion: .backupNewerVersion
        case .wrongPassphrase: .backupWrongPassphrase
        case .damaged: .backupDamaged
        }
    }
}

struct BackupSheet: View {
    private enum Step {
        case passphrase
        case pin
        case saved
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var step = Step.passphrase
    @State private var passphrase = ""
    @State private var repeated = ""
    @State private var pin = ""
    @State private var error: TextKey?
    @State private var working = false
    @State private var file: URL?
    @State private var movesFile = false

    var body: some View {
        content
            .interactiveDismissDisabled(working)
            .fileMover(isPresented: $movesFile, file: file) { result in
                model.forgetBackups()
                if case .success = result { step = .saved } else { error = .operationFailed }
            } onCancellation: {
                model.forgetBackups()
                step = .passphrase
            }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .passphrase:
            PinSheet(title: model.strings(.backupTitle), message: model.strings(.backupBody), error: error) {
                FieldText(
                    title: model.strings(.backupPassphrase), text: $passphrase, identifier: "backupPassphrase",
                    isInvalid: isShort, isSecret: true
                )
                FieldText(
                    title: model.strings(.backupPassphraseRepeat), text: $repeated, identifier: "backupPassphraseRepeat",
                    isInvalid: differs, isSecret: true
                )
                if isShort {
                    ErrorText(text: model.strings(.backupPassphraseShort, BackupFile.minimumPassphraseLength))
                } else if differs {
                    ErrorText(text: model.strings(.backupPassphraseMismatch))
                }
                Text(model.strings(.backupContents)).font(StadeFont.bodySmall).quiet()
                Button(model.strings(.next)) {
                    error = nil
                    step = .pin
                }
                .buttonStyle(StadeFilledButtonStyle())
                .disabled(!BackupFile.accepts(passphrase: passphrase) || passphrase != repeated)
                .accessibilityIdentifier("continue")
            }
        case .pin:
            PinSheet(title: model.strings(.backupTitle), message: model.strings(.backupPinSubtitle), error: error) {
                PinPad(pin: $pin, isInvalid: error != nil, isDisabled: working, submitTitle: .backupAction, onSubmit: export)
            }
        case .saved:
            PinSheet(title: model.strings(.backupTitle), message: model.strings(.backupSaved), error: nil) {
                Button(model.strings(.close)) { dismiss() }
                    .buttonStyle(StadeFilledButtonStyle())
                    .accessibilityIdentifier("backupDone")
            }
        }
    }

    private var isShort: Bool { !passphrase.isEmpty && !BackupFile.accepts(passphrase: passphrase) }
    private var differs: Bool { !repeated.isEmpty && passphrase != repeated }

    private func export(_ entered: String) {
        working = true
        error = nil
        Task {
            switch await model.exportBackup(passphrase: passphrase, pin: entered) {
            case .ready(let exported):
                file = exported
                movesFile = true
            case .wrongPin: error = .wrongPin
            case .failed: error = .operationFailed
            }
            working = false
        }
    }
}

struct RestorePassphraseScreen: View {
    @Environment(AppModel.self) private var model
    @State private var passphrase = ""
    @State private var isWrong = false
    let file: URL
    let onOpen: (OpenedBackup) -> Void
    let onFailure: (BackupFailure?) -> Void

    var body: some View {
        EntryLayout(title: model.strings(.restoreTitle), message: model.strings(.restoreBody)) {
            FieldText(
                title: model.strings(.backupPassphrase), text: $passphrase, identifier: "backupPassphrase",
                isInvalid: isWrong, isSecret: true
            )
            if isWrong { ErrorText(text: model.strings(.backupWrongPassphrase)) }
            Text(model.strings(.restoreNote)).font(StadeFont.bodySmall).quiet()
            Button(action: open) {
                if model.busy { ProgressView().tint(.gray) } else { Text(model.strings(.next)) }
            }
            .buttonStyle(StadeFilledButtonStyle())
            .disabled(passphrase.isEmpty || model.busy)
            .accessibilityIdentifier("continue")
            Button { onFailure(nil) } label: { Text(model.strings(.back)).tapArea() }
                .frame(maxWidth: .infinity)
                .disabled(model.busy)
                .accessibilityIdentifier("back")
        }
    }

    private func open() {
        let entered = passphrase
        isWrong = false
        Task {
            switch await model.checkBackup(file, passphrase: entered) {
            case nil: onOpen(OpenedBackup(file: file, passphrase: entered))
            case .wrongPassphrase: isWrong = true
            case let failure: onFailure(failure)
            }
        }
    }
}
