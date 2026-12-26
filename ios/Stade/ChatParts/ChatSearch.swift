import StadeKit
import StadeUI
import SwiftUI

@MainActor
@Observable
final class ChatSearchState {
    private(set) var isActive = false
    var query = ""
    var filter = SearchFilter.all
    private(set) var hits = [String]()
    private(set) var cursor = 0

    var current: String? { hits.indices.contains(cursor) ? hits[cursor] : nil }
    var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || filter != .all }

    func open() { isActive = true }

    func close() {
        isActive = false
        query = ""
        filter = .all
        show([])
    }

    func show(_ found: [String]) {
        hits = found
        cursor = 0
    }

    func step(forward: Bool) {
        guard !hits.isEmpty else { return }
        cursor = (cursor + (forward ? 1 : hits.count - 1)) % hits.count
    }
}

struct ChatSearchBar: View {
    private struct Request: Equatable {
        let query: String
        let filter: SearchFilter
    }

    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @FocusState private var isFocused: Bool
    @Bindable var state: ChatSearchState
    let search: (String, SearchFilter) async -> [String]

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                Picker(strings(.searchFilterAction), selection: $state.filter) {
                    ForEach(SearchFilter.allCases, id: \.self) { filter in
                        Label(strings(Self.title(filter)), systemImage: Self.symbol(filter)).tag(filter)
                    }
                }
            } label: {
                Image(systemName: Self.symbol(state.filter)).font(.system(size: 18)).frame(width: 44, height: 44)
                    .foregroundStyle(state.filter == .all ? palette.onSurfaceVariant.color : palette.primary.color)
            }
            .accessibilityLabel(strings(.searchFilterAction))
            TextField(
                "", text: $state.query,
                prompt: Text(
                    state.filter == .all ? strings(.searchInChatPlaceholder) : strings(.searchFilterBrowsing, strings(Self.title(state.filter)))
                )
            )
            .typography(.bodyMedium)
            .focused($isFocused)
            .disabled(state.filter != .all)
            .submitLabel(.search)
            .autocorrectionDisabled()
            .onSubmit { state.step(forward: true) }
            .frame(minHeight: 44)
            .accessibilityIdentifier("searchInChat")
            if state.hasQuery {
                Text(
                    state.hits.isEmpty ? strings(.searchInChatNoResults) : strings(.searchInChatCount, state.cursor + 1, state.hits.count)
                )
                .typography(.labelMedium)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .fixedSize()
                .accessibilityIdentifier("searchCount")
                Group {
                    ChatIconButton(symbol: "chevron.up", title: strings(.searchInChatPrevious)) { state.step(forward: false) }
                    ChatIconButton(symbol: "chevron.down", title: strings(.searchInChatNext)) { state.step(forward: true) }
                }
                .disabled(state.hits.isEmpty)
            }
        }
        .onAppear { isFocused = true }
        .onChange(of: state.filter) { if state.filter != .all { state.query = "" } }
        .task(id: Request(query: state.query, filter: state.filter)) {
            guard (try? await Task.sleep(for: .milliseconds(180))) != nil else { return }
            let found = state.hasQuery ? await search(state.query, state.filter) : []
            if !Task.isCancelled { state.show(found) }
        }
    }

    static func title(_ filter: SearchFilter) -> ChatTextKey {
        switch filter {
        case .all: .searchFilterAll
        case .media: .searchFilterMedia
        case .voice: .searchFilterVoice
        case .stickers: .searchFilterStickers
        }
    }

    private static func symbol(_ filter: SearchFilter) -> String {
        switch filter {
        case .all: "line.3.horizontal.decrease"
        case .media: "photo"
        case .voice: "mic"
        case .stickers: "face.smiling"
        }
    }
}
