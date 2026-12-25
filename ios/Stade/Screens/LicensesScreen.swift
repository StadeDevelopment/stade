import StadeKit
import StadeUI
import SwiftUI

struct LicensesScreen: View {
    @Environment(AppModel.self) private var model
    @State private var catalog = try? StadeResources.licenses()

    var body: some View {
        Screen {
            if let catalog {
                Text(model.strings(.openSourceLicensesIntro)).foregroundStyle(.secondary).padding(12)
                ForEach(Array(catalog.components.enumerated()), id: \.element.id) { index, component in
                    NavigationLink { LicenseScreen(catalog: catalog, component: component) } label: {
                        StadeRow(
                            title: component.name, subtitle: "\(component.coordinate) • \(component.license)",
                            position: .at(index, of: catalog.components.count)
                        ) { Chevron() }
                    }
                    .buttonStyle(StadePressStyle())
                }
            } else {
                ErrorText(text: model.strings(.openSourceLicensesUnavailable))
            }
        }
        .navigationTitle(model.strings(.openSourceLicenses))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseScreen: View {
    @Environment(AppModel.self) private var model
    let catalog: LicenseCatalog
    let component: LicensedComponent

    var body: some View {
        Screen {
            StadeRow(title: component.license, subtitle: component.coordinate, position: .single)
            if let attribution = component.attribution { Text(attribution).padding(12) }
            if let source = component.source, let url = URL(string: source) {
                Link(destination: url) { Label(model.strings(.openSourceLicensesSource), systemImage: "arrow.up.forward.square") }
                    .frame(minHeight: 44)
                    .padding(.horizontal, 12)
            }
            ForEach(component.texts, id: \.self) { digest in
                StadeSectionLabel(model.strings(.openSourceLicensesText))
                Text((try? catalog.text(digest)) ?? model.strings(.openSourceLicensesUnavailable))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
            }
        }
        .navigationTitle(component.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
