import StadeKit
import StadeUI
import SwiftUI

struct VersionBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette

    var body: some View {
        if let mismatch = model.snapshot.versionMismatch {
            HStack(spacing: 0) {
                Icon(.systemUpdateAlt, size: 20).padding(.trailing, 12).accessibilityHidden(true)
                Text(model.strings(mismatch.peerIsNewer ? .updateRequiredByYou : .updateRequiredByPeer))
                    .typography(.bodySmall)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("versionBanner")
                Button { Task { await model.dismissVersionNotice() } } label: {
                    Text(model.strings(.updateAction)).typography(.labelLarge).padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(StadePressStyle())
                .accessibilityIdentifier("dismissVersionBanner")
            }
            .foregroundStyle(palette.onErrorContainer.color)
            .padding(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 4))
            .background(palette.errorContainer.color, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }
}
