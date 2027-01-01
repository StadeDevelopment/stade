import StadeKit
import SwiftUI

struct RadarHost: View {
    @Environment(AppModel.self) private var model
    @Environment(\.appStrings) private var strings
    @State private var controller: RadarController?
    @State private var progress: InviteProgress?
    @State private var joined: String?
    @Binding var showsSettings: Bool
    var topClearance: CGFloat = 0
    var bottomClearance: CGFloat = 0

    var body: some View {
        Group {
            if let controller {
                RadarScreen(
                    controller: controller, isInvisible: model.setting(\.radarInvisible),
                    suppressesIntro: model.setting(\.radarIntroSuppressed), showsSettings: $showsSettings,
                    topClearance: topClearance, bottomClearance: bottomClearance, joined: joined, add: { candidate in
                        joined = nil
                        let answer = await model.addFromRadar(candidate, strings)
                        progress = answer.progress
                        return answer.text
                    }
                ) { size in
                    if let identity = model.snapshot.identity {
                        Avatar(name: identity.nickname, key: identity.signingKey, size: size, picture: model.profile.avatar)
                    }
                }
            } else {
                Color.clear
            }
        }
        .modifier(FollowsInvite(progress: $progress) { joined = strings(.contactAdded, $0.name) } onTimeout: {})
        .task { if controller == nil { controller = await model.makeRadar() } }
    }
}

extension AppModel {
    func setting<Value: Sendable>(_ path: WritableKeyPath<PlatformSettings, Value> & Sendable) -> Binding<Value> {
        Binding { self.snapshot.settings.platform[keyPath: path] } set: { value in
            Task { await self.perform { try await $0.update { $0.platform[keyPath: path] = value } } }
        }
    }

    func makeRadar() async -> RadarController? {
        guard let session = await perform({ $0 }) else { return nil }
        return RadarController(session: session) { [weak self] in self?.ownAddresses ?? [] }
    }

    func addFromRadar(_ candidate: RadarCandidate, _ strings: AppStrings) async -> (text: String, progress: InviteProgress?) {
        switch await answerInvitation(candidate.code, alias: "") {
        case .joining(let progress):
            let accepted = strings(.inviteAccepted, progress.name, progress.addresses.count)
            return (candidate.isLocalOnly ? accepted + "\n" + strings(.inviteLanOnlyWarning) : accepted, progress)
        case .waiting(let text), .known(let text), .refused(let text): return (text, nil)
        }
    }
}
