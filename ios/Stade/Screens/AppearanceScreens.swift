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
                            Image(systemName: "checkmark")
                                .icon(13, weight: .bold)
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

    var body: some View {
        Panel(title: model.strings(.settingsLanguage), top: 12) {
            ForEach(Array(StadeLanguage.allCases.enumerated()), id: \.element) { index, language in
                RowButton(
                    title: language.displayName, position: .at(index, of: StadeLanguage.allCases.count), identifier: "language." + language.rawValue
                ) { model.language = language } trailing: {
                    if model.language == language {
                        Image(systemName: "checkmark").icon(20, weight: .semibold).foregroundStyle(palette.primary.color).accessibilityHidden(true)
                    }
                }
                .accessibilityAddTraits(model.language == language ? .isSelected : [])
            }
        }
    }
}
