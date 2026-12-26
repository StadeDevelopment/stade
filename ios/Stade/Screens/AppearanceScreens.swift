import StadeKit
import StadeUI
import SwiftUI

struct ThemeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette

    var body: some View {
        Panel(title: model.strings(.settingsTheme)) {
            Text(model.strings(.themeSubtitle))
                .typography(.bodyMedium)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .padding(.horizontal, 4)
                .padding(.vertical, 12)
            HStack(alignment: .top, spacing: 12) {
                ForEach(AppTheme.allCases, id: \.self, content: tile)
            }
        }
    }

    private func tile(_ theme: AppTheme) -> some View {
        let isSelected = model.theme == theme, shape = RoundedRectangle(cornerRadius: 18)
        return Button { model.theme = theme } label: {
            VStack(spacing: 8) {
                preview(theme)
                    .aspectRatio(0.62, contentMode: .fit)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(isSelected ? palette.primary.color : palette.outlineVariant.color, lineWidth: isSelected ? 2 : 1) }
                    .overlay(alignment: .topTrailing) {
                        if isSelected {
                            Icon(.check, size: 13)
                                .foregroundStyle(palette.onPrimary.color)
                                .frame(width: 20, height: 20)
                                .background(palette.primary.color, in: Circle())
                                .padding(6)
                        }
                    }
                Text(model.strings(theme.title))
                    .typography(.labelLarge)
                    .foregroundStyle(isSelected ? palette.primary.color : palette.onSurfaceVariant.color)
                    .padding(.bottom, 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityLabel(model.strings(theme.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("theme." + theme.rawValue)
    }

    private func preview(_ theme: AppTheme) -> some View {
        HStack(spacing: 0) {
            if theme != .dark { ThemeMock().environment(\.colorScheme, .light) }
            if theme != .light { ThemeMock().environment(\.colorScheme, .dark) }
        }
    }
}

private struct ThemeMock: View {
    @Environment(\.stadePalette) private var palette

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 5) {
                Circle().fill(palette.primary.color).frame(width: 10, height: 10)
                Capsule().fill(palette.onSurfaceVariant.color.opacity(0.5)).frame(height: 4)
            }
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(palette.surfaceContainerHighest.color)
            bubble(palette.surfaceContainerHigh.color, .leading, 0.72)
            bubble(palette.primary.color, .trailing, 0.6)
            bubble(palette.surfaceContainerHigh.color, .leading, 0.52)
            Spacer(minLength: 0)
            palette.surfaceContainer.color.frame(height: 16)
        }
        .background(palette.background.color)
    }

    private func bubble(_ color: Color, _ alignment: Alignment, _ fraction: CGFloat) -> some View {
        GeometryReader { proxy in
            RoundedRectangle(cornerRadius: 7)
                .fill(color)
                .frame(width: proxy.size.width * fraction)
                .frame(maxWidth: .infinity, alignment: alignment)
        }
        .frame(height: 13)
        .padding(.horizontal, 6)
    }
}

struct LanguageScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var isSearching = false
    @State private var query = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if isSearching { searchBar } else {
                TopBar(tone: palette.primaryContainer, onBack: model.back) { BarTitle(text: model.strings(.languageTitle)) } actions: {
                    Button {
                        isSearching = true
                        isFocused = true
                    } label: { Icon(.search, size: 24).frame(width: 48, height: 48).contentShape(Rectangle()) }
                        .accessibilityLabel(model.strings(.search))
                        .accessibilityIdentifier("languageSearchOpen")
                }
            }
            LanguagePicker(locale: $model.language, query: query, isSearching: isSearching)
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(model.strings(.languageTitle))
    }

    private var searchBar: some View {
        HStack(spacing: 0) {
            Button {
                isSearching = false
                query = ""
            } label: { Icon(.close, size: 24).frame(width: 48, height: 48).contentShape(Rectangle()) }
                .buttonStyle(StadePressStyle())
                .accessibilityLabel(model.strings(.closeSearch))
                .accessibilityIdentifier("languageSearchClose")
            TextField(model.strings(.languageSearchPlaceholder), text: $query)
                .typography(.bodyLarge)
                .focused($isFocused)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .accessibilityIdentifier("languageSearch")
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 64)
        .background(palette.primaryContainer.color, ignoresSafeAreaEdges: .top)
        .onAppear { isFocused = true }
    }
}
