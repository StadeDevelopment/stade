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

struct BackupDialog: View {
    private enum Step {
        case details
        case passphrase
        case pin
        case saved
    }

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var step = Step.details
    @State private var passphrase = ""
    @State private var repeated = ""
    @State private var error: String?
    @State private var attempt = 0
    @State private var working = false
    @State private var file: URL?
    @State private var movesFile = false
    @State private var contents: BackupContents?
    let close: () -> Void

    var body: some View {
        content
            .foregroundStyle(palette.onBackground.color)
            .tint(palette.primary.color)
            .task { contents = try? await model.session?.backupContents() }
            .fileMover(isPresented: $movesFile, file: file) { result in
                model.forgetBackups()
                if case .success = result { step = .saved } else { error = model.strings(.operationFailed) }
            } onCancellation: {
                model.forgetBackups()
                step = .passphrase
            }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .details: details
        case .passphrase: secret
        case .pin:
            PinPrompt(
                title: model.strings(.backupTitle), message: model.strings(.backupPinSubtitle), error: error,
                attempt: attempt, isBusy: working,
                cancel: Keypad.Cancel(title: model.strings(.cancel), identifier: "cancel", action: close),
                onEdit: { error = nil }, onSubmit: export
            ) {
                if let biometrics = model.gateBiometrics {
                    Button(action: exportWithBiometrics) { Label(biometrics.title, systemImage: biometrics.symbol) }
                        .buttonStyle(.action(.text))
                        .disabled(working)
                        .accessibilityIdentifier("backupBiometrics")
                        .padding(.top, 16)
                }
            }
            .task {
                guard model.canUseBiometrics, (try? await Task.sleep(for: .milliseconds(220))) != nil else { return }
                exportWithBiometrics()
            }
        case .saved:
            MessageDialog(icon: .checkCircle, title: model.strings(.backupTitle)) {
                Text(model.strings(.backupSaved))
            } actions: {
                Button(model.strings(.close), action: close).buttonStyle(.action(.text)).accessibilityIdentifier("backupDone")
            }
        }
    }

    private var details: some View {
        MessageDialog(icon: .save, title: model.strings(.backupDetailTitle)) {
            VStack(alignment: .leading, spacing: 10) {
                item(.person, .backupDetailIdentity)
                item(.chat, .backupDetailChats)
                item(.star, .backupExportContentsExtras)
                item(.lock, .backupDetailPin)
                if let contents {
                    item(.key, contents.hasOnionAddress ? .backupExportContentsOnion : .backupExportContentsNoOnion)
                    Text(model.strings(.backupExportSize, contents.size)).typography(.labelLarge).foregroundStyle(palette.primary.color)
                }
                Text(model.strings(.backupContents)).typography(.bodySmall)
                Text(model.strings(.backupDetailWarning)).typography(.bodySmall)
            }
        } actions: {
            Button(model.strings(.cancel), action: close).buttonStyle(.action(.text)).accessibilityIdentifier("cancel")
            Button(model.strings(.next)) { step = .passphrase }.buttonStyle(.action()).accessibilityIdentifier("backupContinue")
        }
    }

    private func item(_ icon: StadeIcon, _ text: TextKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Icon(icon, size: 18).accessibilityHidden(true)
            Text(model.strings(text)).foregroundStyle(palette.onBackground.color)
        }
    }

    private var secret: some View {
        MessageDialog(title: model.strings(.backupTitle)) {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.strings(.backupBody)).padding(.bottom, 6)
                OutlinedField(
                    title: model.strings(.backupPassphrase), text: $passphrase, identifier: "backupPassphrase", isSecret: true, isInvalid: isShort
                )
                if isShort { ErrorText(text: model.strings(.backupPassphraseShort, BackupFile.minimumPassphraseLength)) }
                OutlinedField(
                    title: model.strings(.backupPassphraseRepeat), text: $repeated, identifier: "backupPassphraseRepeat",
                    isSecret: true, isInvalid: differs
                )
                if differs { ErrorText(text: model.strings(.backupPassphraseMismatch)) }
            }
        } actions: {
            Button(model.strings(.cancel), action: close).buttonStyle(.action(.text)).accessibilityIdentifier("cancel")
            Button(model.strings(.backupAction)) {
                error = nil
                step = .pin
            }
            .buttonStyle(.action(.text))
            .disabled(!BackupFile.accepts(passphrase: passphrase) || passphrase != repeated)
            .accessibilityIdentifier("continue")
        }
    }

    private var isShort: Bool { !passphrase.isEmpty && !BackupFile.accepts(passphrase: passphrase) }
    private var differs: Bool { !repeated.isEmpty && passphrase != repeated }

    private func export(_ entered: String) {
        finish { await model.exportBackup(passphrase: passphrase, pin: entered) }
    }

    private func exportWithBiometrics() { finish { await model.exportBackupWithBiometrics(passphrase: passphrase) } }

    private func finish(_ export: @escaping () async -> AppModel.BackupExport) {
        guard !working else { return }
        working = true
        error = nil
        Task {
            switch await export() {
            case .ready(let exported):
                file = exported
                movesFile = true
            case .wrongPin: refuse(model.strings(.currentPinWrong))
            case .refused(let reason): refuse(reason)
            case .cancelled: break
            case .failed: refuse(model.strings(.operationFailed))
            }
            working = false
        }
    }

    private func refuse(_ reason: String) {
        error = reason
        attempt += 1
    }
}

struct BackupCheckDialog: View {
    @Environment(AppModel.self) private var model
    @State private var passphrase = ""
    @State private var picksFile = false
    @State private var isWorking = false
    @State private var result: String?
    let close: () -> Void

    var body: some View {
        Group {
            if let result {
                MessageDialog(title: model.strings(.backupSection)) {
                    Text(result).accessibilityIdentifier("backupCheckResult")
                } actions: {
                    Button(model.strings(.closeAction), action: close).buttonStyle(.action(.text)).accessibilityIdentifier("backupCheckDone")
                }
            } else { entry }
        }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.data]) { picked in
            if case .success(let file) = picked { check(file) }
        }
        .onDisappear {
            passphrase = ""
            model.forgetBackups()
        }
    }

    private var entry: some View {
        MessageDialog(title: model.strings(.backupVerifyDialogTitle)) {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.strings(.backupVerifyDialogBody)).padding(.bottom, 6)
                OutlinedField(
                    title: model.strings(.backupPassphrase), text: $passphrase, identifier: "backupPassphrase", isSecret: true, isInvalid: isShort
                )
                if isShort { ErrorText(text: model.strings(.backupPassphraseShort)) }
            }
        } actions: {
            Button(model.strings(.cancel), action: close).buttonStyle(.action(.text)).disabled(isWorking).accessibilityIdentifier("cancel")
            Button { picksFile = true } label: {
                if isWorking { ProgressView() } else { Text(model.strings(.backupVerifyAction)) }
            }
            .buttonStyle(.action(.text))
            .disabled(isWorking || !BackupFile.accepts(passphrase: passphrase))
            .accessibilityIdentifier("continue")
        }
    }

    private var isShort: Bool { !passphrase.isEmpty && !BackupFile.accepts(passphrase: passphrase) }

    private func check(_ file: URL) {
        let entered = passphrase
        isWorking = true
        Task {
            let copy = await model.importBackup(file)
            result = if let copy { model.describe(await model.verifyBackup(copy, passphrase: entered)) } else { model.strings(.backupNotABackup) }
            isWorking = false
        }
    }
}

extension AppModel {
    func describe(_ check: Result<BackupContents, BackupFailure>) -> String {
        switch check {
        case .success(let contents):
            strings(.backupVerifyOk, contents.size) + (contents.hasOnionAddress ? "" : "\n\n" + strings(.backupVerifyOkNoOnion))
        case .failure(let failure): strings(failure.text)
        }
    }
}

struct RestorePassphraseScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var passphrase = ""
    @State private var isWrong = false
    let file: URL
    let onOpen: (OpenedBackup) -> Void
    let onFailure: (BackupFailure?) -> Void

    var body: some View {
        EntryScreen {
            BrandMark(size: 64).padding(.bottom, 14)
            Text(model.strings(.restoreTitle)).typography(.titleLarge).accessibilityAddTraits(.isHeader)
            quiet(.restoreBody, .bodyMedium).padding(.top, 6).padding(.bottom, 24)
            VStack(spacing: 12) {
                OutlinedField(
                    title: model.strings(.backupPassphrase), text: $passphrase, identifier: "backupPassphrase", isSecret: true, isInvalid: isWrong
                )
                .multilineTextAlignment(.leading)
                if isWrong { ErrorText(text: model.strings(.backupWrongPassphrase)) }
                quiet(.restoreNote, .bodySmall)
                Button(action: open) {
                    if model.busy { ProgressView() } else { Text(model.strings(.next)) }
                }
                .buttonStyle(.action(fills: true))
                .disabled(passphrase.isEmpty || model.busy)
                .accessibilityIdentifier("continue")
                Button(model.strings(.back)) { onFailure(nil) }
                    .buttonStyle(.action(.text))
                    .disabled(model.busy)
                    .accessibilityIdentifier("back")
            }
            .frame(minWidth: 280, maxWidth: 420)
        }
    }

    private func quiet(_ key: TextKey, _ style: TypeStyle) -> some View {
        Text(model.strings(key)).typography(style).foregroundStyle(palette.onSurfaceVariant.color).frame(maxWidth: 420)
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
