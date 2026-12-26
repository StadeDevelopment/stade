import StadeKit
import StadeUI
import SwiftUI

struct LicensesScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var catalog = try? StadeResources.licenses()
    @State private var opened = Set<String>()

    var body: some View {
        VStack(spacing: 0) {
            TopBar(model.strings(.openSourceLicenses), tone: palette.primaryContainer) { model.back() }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let catalog {
                        note(.openSourceLicensesIntro)
                        ForEach(catalog.components) { component in row(component, in: catalog) }
                    } else {
                        note(.openSourceLicensesUnavailable)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(model.strings(.openSourceLicenses))
    }

    private func note(_ key: TextKey) -> some View {
        Text(model.strings(key)).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color).padding(12)
    }

    private func row(_ component: LicensedComponent, in catalog: LicenseCatalog) -> some View {
        let isOpen = opened.contains(component.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button { opened.formSymmetricDifference([component.id]) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(component.name).typography(.bodyLarge)
                    Text(component.license).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color)
                }
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(StadePressStyle())
            if isOpen { details(component, in: catalog) }
        }
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 12))
    }

    private func details(_ component: LicensedComponent, in catalog: LicenseCatalog) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(component.coordinate).typography(.labelMedium)
            if let attribution = component.attribution { Text(attribution).typography(.bodySmall) }
            if let source = component.source { Text(model.strings(.openSourceLicensesSource) + ": " + source).typography(.bodySmall) }
            ForEach(component.texts, id: \.self) { digest in
                Text(model.strings(.openSourceLicensesText)).typography(.titleSmall).padding(.top, 12).accessibilityAddTraits(.isHeader)
                Text((try? catalog.text(digest)) ?? model.strings(.openSourceLicensesUnavailable))
                    .typography(.bodySmall, design: .monospaced)
                    .foregroundStyle(palette.onSurfaceVariant.color)
            }
        }
        .textSelection(.enabled)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }
}
