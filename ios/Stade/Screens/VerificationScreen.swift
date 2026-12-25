import StadeKit
import StadeUI
import SwiftUI

enum ScannedIdentity: Equatable {
    case matches
    case different
    case notStadeID

    init(_ text: String, expected: String) {
        let code = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.uppercased().hasPrefix("STADE-"), code.count <= expected.count, StadeID.isValid(code) else {
            self = .notStadeID
            return
        }
        self = StadeID.normalize(code) == expected ? .matches : .different
    }
}

struct VerificationScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var access = CameraAccess.current
    @State private var result: ScannedIdentity?
    let contactID: String
    let nickname: String
    let onVerified: () -> Void

    var body: some View {
        NavigationStack {
            Screen {
                VStack(spacing: 16) {
                    Text(model.strings(.scanBody, nickname)).foregroundStyle(.secondary)
                    if result == .matches {
                        Label(model.strings(.scanMatches, nickname), systemImage: "checkmark.shield.fill")
                            .font(StadeFont.titleMedium)
                            .accessibilityIdentifier("scanMatches")
                        Button(model.strings(.close)) { dismiss() }
                            .buttonStyle(StadeFilledButtonStyle())
                            .accessibilityIdentifier("scanDone")
                    } else {
                        camera
                        if let result {
                            ErrorText(text: model.strings(result == .different ? .scanDifferent : .scanNotStadeID, nickname))
                        }
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
            }
            .navigationTitle(model.strings(.scanTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(model.strings(.cancel)) { dismiss() }.accessibilityIdentifier("cancel")
                }
            }
        }
        .task { access = await CameraAccess.request() }
        .onChange(of: scenePhase) { if scenePhase == .active, access != .undecided { access = .current } }
        .onChange(of: result) { if let result { AccessibilityNotification.Announcement(announcement(result)).post() } }
    }

    @ViewBuilder private var camera: some View {
        switch access {
        case .ready:
            CodeScanner(onCode: read)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 420)
                .clipShape(RoundedRectangle(cornerRadius: StadeRadius.large))
                .accessibilityElement()
                .accessibilityLabel(model.strings(.scanCamera))
        case .undecided:
            ProgressView().accessibilityLabel(model.strings(.loading))
        case .denied:
            fallback(.cameraDenied)
            Button(model.strings(.openSettings)) {
                if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
            }
            .buttonStyle(StadeFilledButtonStyle(.tonal))
        case .missing:
            fallback(.cameraMissing)
        }
    }

    private func fallback(_ message: TextKey) -> some View {
        Label(model.strings(message), systemImage: "video.slash.fill").accessibilityIdentifier("cameraFallback")
    }

    private func announcement(_ result: ScannedIdentity) -> String {
        let key: TextKey = switch result {
        case .matches: .scanMatches
        case .different: .scanDifferent
        case .notStadeID: .scanNotStadeID
        }
        return model.strings(key, nickname)
    }

    private func read(_ text: String) {
        guard result != .matches else { return }
        let scanned = ScannedIdentity(text, expected: contactID)
        guard scanned != result else { return }
        guard scanned == .matches else {
            result = scanned
            return
        }
        Task {
            guard await model.perform({ try await $0.setVerified(contactID, true) }) != nil else { return }
            result = .matches
            onVerified()
        }
    }
}
