import StadeKit
import StadeSecurity
import StadeUI
import SwiftUI

struct LinkPreviewCard: View {
    @Environment(\.stadePalette) private var palette
    let preview: LinkPreview
    let isOutgoing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(preview.title).typography(.titleSmall).lineLimit(1)
            if !preview.description.isEmpty { Text(preview.description).typography(.bodySmall).lineLimit(2).opacity(0.8) }
            Text(URL(string: preview.url)?.host() ?? preview.url).typography(.labelMedium).lineLimit(1).opacity(0.6)
        }
        .modifier(MessageCard(isOutgoing: isOutgoing))
        .accessibilityElement(children: .combine)
    }
}

private struct MessageCard: ViewModifier {
    @Environment(\.stadePalette) private var palette
    let isOutgoing: Bool

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .foregroundStyle(isOutgoing ? palette.onPrimary.color : palette.onBackground.color)
            .background(
                isOutgoing ? palette.onPrimary.color.opacity(0.14) : palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 10)
            )
    }
}

struct MoneroPaymentCard: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @Environment(\.openURL) private var openURL
    @State private var code: CGImage?
    @State private var status: ChatTextKey?
    let payment: MoneroPayment
    let isOutgoing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label { Text(strings(.moneroPaymentLabel)) } icon: { Icon(.payments, size: 20) }.typography(.titleSmall)
            if let amount = payment.amount { Text(strings(.moneroAmountLabel, amount)).typography(.bodySmall) }
            Text(payment.address.prefix(18) + "…" + payment.address.suffix(6)).typography(.labelMedium).opacity(0.7)
                .accessibilityLabel(payment.address)
            if let code {
                Image(decorative: code, scale: 1).interpolation(.none).resizable()
                    .frame(width: 118, height: 118)
                    .padding(6)
                    .background(.white, in: RoundedRectangle(cornerRadius: 6))
                    .frame(maxWidth: .infinity)
            }
            HStack(spacing: 8) {
                Button { open() } label: { Text(strings(.openInWalletAction)).frame(maxWidth: .infinity) }
                Button {
                    SensitivePasteboard.copy(payment.address, expiresAfter: 120)
                    status = .addressCopied
                } label: { Text(strings(.copyAddressAction)).frame(maxWidth: .infinity) }
            }
            .buttonStyle(.action(.tonal))
            if let status { Text(strings(status)).typography(.labelMedium).opacity(0.7) }
        }
        .modifier(MessageCard(isOutgoing: isOutgoing))
        .task(id: payment) {
            let payment = payment
            code = await Task.detached { payment.code }.value
        }
        .accessibilityIdentifier("moneroPayment")
    }

    private func open() {
        guard let address = URL(string: payment.uri) else { return status = .noMoneroWalletFound }
        openURL(address) { isOpened in status = isOpened ? nil : .noMoneroWalletFound }
    }
}
