import StadeKit
import SwiftUI

struct RadarHost: View {
    @Environment(AppModel.self) private var model
    @Environment(\.appStrings) private var strings
    @State private var controller: RadarController?
    @Binding var showsSettings: Bool
    var topClearance: CGFloat = 0
    var bottomClearance: CGFloat = 0

    var body: some View {
        Group {
            if let controller {
                RadarScreen(
                    controller: controller, isInvisible: model.setting(\.radarInvisible),
                    suppressesIntro: model.setting(\.radarIntroSuppressed), showsSettings: $showsSettings,
                    topClearance: topClearance, bottomClearance: bottomClearance, add: { await model.addFromRadar($0, strings) }
                ) { size in
                    PlatformAvatar(name: model.snapshot.identity?.nickname ?? "", size: size)
                }
            } else {
                Color.clear
            }
        }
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

    func addFromRadar(_ candidate: RadarCandidate, _ strings: AppStrings) async -> String {
        switch await accept(candidate.code, alias: "") {
        case .added(let name):
            guard candidate.hasAddresses else { return strings(.inviteAcceptedNoAddr) }
            let added = strings(.contactAdded, name)
            return candidate.isLocalOnly ? added + "\n" + strings(.inviteLanOnlyWarning) : added
        case .updated: return strings(.alreadyAdded, candidate.stadeID)
        case .refused, .differentKeys, .failed: return strings(.invalidInvite)
        }
    }
}
