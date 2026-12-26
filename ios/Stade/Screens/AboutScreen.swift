import StadeKit
import StadeUI
import SwiftUI

struct AboutScreen: View {
    private struct Social: Identifiable {
        let name: String
        let handle: String
        let image: Image
        let address: String
        var id: String { address }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model.strings(.settingsAbout), tone: palette.primaryContainer) { model.back() }
            ScrollView {
                VStack(spacing: 0) {
                    header
                    label(.aboutFollow)
                    VStack(spacing: 2) {
                        let links = links
                        ForEach(Array(links.enumerated()), id: \.element.id) { index, link in
                            row(link, isFirst: index == 0, isLast: index == links.count - 1)
                        }
                    }
                    .padding(.horizontal, 16)
                    label(.openSourceLicenses)
                    licenses.padding(.horizontal, 16)
                }
                .padding(.bottom, 32)
            }
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(model.strings(.settingsAbout))
    }

    private var links: [Social] {
        [
            Social(name: "X", handle: "@stadeapp", image: Image("BrandX"), address: "https://x.com/stadeapp"),
            Social(name: "Instagram", handle: "@stade.dev", image: Image("BrandInstagram"), address: "https://instagram.com/stade.dev"),
            Social(name: "GitHub", handle: "StadeDevelopment", image: Image("BrandGitHub"), address: "https://github.com/StadeDevelopment"),
            Social(name: "Discord", handle: "https://discord.gg/stade", image: Image("BrandDiscord"), address: "https://discord.gg/stade"),
            Social(name: "Website", handle: "stade.dev", image: Image(systemName: "globe"), address: "https://stade.dev"),
            Social(name: "Email", handle: "contact@stade.dev", image: Image(systemName: "envelope.fill"), address: "mailto:contact@stade.dev")
        ]
    }

    private var header: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return VStack(spacing: 0) {
            BrandMark(size: 96).padding(.bottom, 12)
            Text("Stade").typography(.headlineSmall)
            Text(model.strings(.aboutVersion, version)).typography(.labelMedium).opacity(0.65).padding(.top, 4)
            Text(model.strings(.aboutDescription)).typography(.bodyMedium).opacity(0.85).multilineTextAlignment(.center).padding(.top, 12)
        }
        .foregroundStyle(palette.onPrimaryContainer.color)
        .padding(.top, 24)
        .padding(.horizontal, 24)
        .padding(.bottom, 32)
        .frame(maxWidth: .infinity)
        .background(palette.primaryContainer.color, in: UnevenRoundedRectangle(bottomLeadingRadius: 28, bottomTrailingRadius: 28))
    }

    private func label(_ key: TextKey) -> some View {
        Text(model.strings(key).uppercased(with: model.language.locale))
            .typography(.labelSmall)
            .foregroundStyle(palette.primary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 28)
            .padding(.top, 24)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ link: Social, isFirst: Bool, isLast: Bool) -> some View {
        let top: CGFloat = isFirst ? 16 : 4, bottom: CGFloat = isLast ? 16 : 4
        let shape = UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top)
        return Button { if let url = URL(string: link.address) { openURL(url) } } label: {
            content(link.name, link.handle, link.image, opens: true).background(palette.surfaceContainerHigh.color, in: shape)
        }
        .buttonStyle(StadePressStyle())
        .accessibilityAddTraits(.isLink)
    }

    private var licenses: some View {
        Button { model.open(.licenses) } label: {
            content(
                model.strings(.openSourceLicenses), model.strings(.openSourceLicensesSubtitle), Image(systemName: "doc.text.fill"), opens: false
            )
            .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(StadePressStyle())
        .accessibilityIdentifier("licenses")
    }

    private func content(_ title: String, _ detail: String, _ image: Image, opens: Bool) -> some View {
        HStack(spacing: 14) {
            image
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
                .foregroundStyle(palette.primary.color)
                .frame(width: 40, height: 40)
                .background(palette.primary.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).typography(.bodyLarge).foregroundStyle(palette.onBackground.color)
                Text(detail).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if opens {
                Image(systemName: "arrow.up.forward.square").icon(18).foregroundStyle(palette.onSurfaceVariant.color).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contentShape(Rectangle())
    }
}
