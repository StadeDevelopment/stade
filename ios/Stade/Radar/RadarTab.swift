import StadeKit
import StadeUI
import SwiftUI

struct RadarTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @State private var showsSettings = false
    @ScaledMetric(relativeTo: .caption2) private var label: CGFloat = 16
    var isPanel = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                IdentityHeader()
                Spacer(minLength: 8)
                PillButton(icon: .tune, label: model.strings(.radarSettingsTitle), identifier: "radarSettings") { showsSettings = true }
            }
            .padding(.leading, 16)
            .padding(.trailing, 22)
            .frame(minHeight: 64)
            RadarHost(showsSettings: $showsSettings, bottomClearance: isPanel ? 0 : HomeActionBar.clearance(label: label))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.background.color, ignoresSafeAreaEdges: .all)
        .navigationTitle(model.strings(.radarTitle))
    }
}
