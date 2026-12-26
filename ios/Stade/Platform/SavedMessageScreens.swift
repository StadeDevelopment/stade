import StadeKit
import SwiftUI

struct StarredScreen: View {
    @Environment(AppModel.self) private var model
    @State private var messages = [StarredMessage]()

    var body: some View {
        StarredMessagesList(messages: messages, onBack: model.back) { entry in
            model.open(route(to: entry))
        } onUnstar: { entries in
            Task {
                await model.perform { session in
                    for entry in entries {
                        try await session.setStarred(false, message: entry.message.id, scope: entry.reference.scope, in: entry.reference.chatID)
                    }
                }
                await load()
            }
        }
        .task(id: model.revision) { await load() }
    }

    private func route(to entry: StarredMessage) -> Route {
        let id = entry.reference.chatID, message = entry.message.id
        return switch entry.reference.scope {
        case .direct: .chat(id, message: message)
        case .group: .group(id, message: message)
        case .stadium: .stadium(id, message: message)
        }
    }

    private func load() async { messages = (try? await model.session?.starredMessages()) ?? [] }
}

struct ArchiveSettingsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var keepsArchived = true
    @State private var archived = [String]()

    var body: some View {
        ArchiveSettings(keepsArchived: Binding { keepsArchived } set: { keeps in
            keepsArchived = keeps
            Task { await model.perform { try await $0.setUnarchivesOnMessage(!keeps) } }
        }, archivedCount: archived.count, onBack: model.back) {
            let keys = archived
            Task {
                await model.perform { session in
                    for key in keys { try await session.setArchived(false, chat: key) }
                }
                await load()
            }
        }
        .task(id: model.revision) { await load() }
    }

    private func load() async {
        guard let session = model.session, let attributes = try? await session.chatAttributes(),
              let preferences = try? await session.preferences()
        else { return }
        archived = attributes.filter(\.value.isArchived).keys.sorted()
        keepsArchived = !preferences.unarchivesOnMessage
    }
}
