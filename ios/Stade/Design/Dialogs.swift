import StadeKit
import StadeUI
import SwiftUI

private struct DialogCover<Card: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @Binding var isPresented: Bool
    let dismissable: Bool
    @ViewBuilder let card: Card

    var body: some View {
        ZStack {
            Color.black.opacity(visible ? 0.45 : 0)
                .ignoresSafeArea()
                .onTapGesture { if dismissable { isPresented = false } }
                .accessibilityHidden(true)
            card
                .scaleEffect(visible || reduceMotion ? 1 : 0.92)
                .opacity(visible ? 1 : 0)
        }
        .presentationBackground(.clear)
        .onAppear { withAnimation(.easeOut(duration: 0.18)) { visible = true } }
        .accessibilityAction(.escape) { if dismissable { isPresented = false } }
    }
}

private struct DialogPresenter<Card: View>: ViewModifier {
    @Binding var isPresented: Bool
    var dismissable = true
    @ViewBuilder let card: () -> Card

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $isPresented) {
                DialogCover(isPresented: $isPresented, dismissable: dismissable, card: card)
            }
            .transaction(value: isPresented) { $0.disablesAnimations = true }
    }
}

struct DialogCard<Content: View>: View {
    @Environment(\.stadePalette) private var palette
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            stack
            ScrollView { stack }
        }
        .foregroundStyle(palette.onBackground.color)
        .tint(palette.primary.color)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 28))
        .frame(maxWidth: 400)
        .padding(.horizontal, 24)
        .padding(.vertical, 32)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dialog")
    }

    private var stack: some View { VStack(spacing: 16) { content }.padding(24) }
}

struct MessageDialog<Content: View, Actions: View>: View {
    @Environment(\.stadePalette) private var palette
    var symbol: String?
    var isDestructive = false
    let title: String
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        DialogCard {
            if let symbol {
                Image(systemName: symbol)
                    .icon(24)
                    .foregroundStyle(isDestructive ? palette.error.color : palette.onSurfaceVariant.color)
                    .accessibilityHidden(true)
            }
            Text(title)
                .typography(.headlineSmall)
                .multilineTextAlignment(symbol == nil ? .leading : .center)
                .frame(maxWidth: .infinity, alignment: symbol == nil ? .leading : .center)
                .accessibilityAddTraits(.isHeader)
            content
                .typography(.bodyMedium)
                .foregroundStyle(palette.onSurfaceVariant.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { actions }
                VStack(alignment: .trailing, spacing: 8) { actions }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 8)
        }
    }
}

extension View {
    func dialog(isPresented: Binding<Bool>, dismissable: Bool = true, @ViewBuilder card: @escaping () -> some View) -> some View {
        modifier(DialogPresenter(isPresented: isPresented, dismissable: dismissable, card: card))
    }

    func confirmation(
        _ title: String, message: String, symbol: String, isPresented: Binding<Bool>,
        confirm: String, cancel: String, action: @escaping () -> Void
    ) -> some View {
        dialog(isPresented: isPresented) {
            MessageDialog(symbol: symbol, isDestructive: true, title: title) { Text(message) } actions: {
                Button(cancel) { isPresented.wrappedValue = false }.buttonStyle(.action(.text)).accessibilityIdentifier("dialogCancel")
                Button(confirm) {
                    isPresented.wrappedValue = false
                    action()
                }
                .buttonStyle(.action(.destructive))
                .accessibilityIdentifier("dialogConfirm")
            }
        }
    }

    func information(_ title: String, message: String, isPresented: Binding<Bool>, close: String) -> some View {
        dialog(isPresented: isPresented) {
            MessageDialog(symbol: "info.circle", title: title) { Text(message) } actions: {
                Button(close) { isPresented.wrappedValue = false }.buttonStyle(.action(.text)).accessibilityIdentifier("dialogClose")
            }
        }
    }
}
