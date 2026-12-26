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

private struct BottomSheet<Content: View>: View {
    private static var dismissal: CGFloat { 100 }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.stadePalette) private var palette
    @State private var visible = false
    @State private var height: CGFloat = 0
    @GestureState private var drag: CGFloat = 0
    @Binding var isPresented: Bool
    @ViewBuilder let content: Content

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(visible ? 0.45 : 0)
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                Capsule()
                    .fill(palette.onSurfaceVariant.color.opacity(0.4))
                    .frame(width: 32, height: 4)
                    .padding(.vertical, 22)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture()
                            .updating($drag) { value, state, _ in state = max(value.translation.height, 0) }
                            .onEnded { if $0.translation.height > Self.dismissal { isPresented = false } }
                    )
                    .accessibilityHidden(true)
                ScrollView {
                    content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: height)
            }
            .foregroundStyle(palette.onBackground.color)
            .tint(palette.primary.color)
            .frame(maxWidth: 640)
            .background {
                UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
                    .fill(palette.surfaceContainerLow.color)
                    .ignoresSafeArea(edges: .bottom)
            }
            .offset(y: drag)
            .opacity(visible || !reduceMotion ? 1 : 0)
            .offset(y: visible || reduceMotion ? 0 : height + 120)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("bottomSheet")
        }
        .presentationBackground(.clear)
        .onAppear { withAnimation(.easeOut(duration: 0.25)) { visible = true } }
        .accessibilityAction(.escape) { isPresented = false }
    }
}

struct DialogCard<Content: View>: View {
    @Environment(\.stadePalette) private var palette
    @State private var height: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 16) { content }
                .padding(24)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: height)
        .foregroundStyle(palette.onBackground.color)
        .tint(palette.primary.color)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 28))
        .frame(maxWidth: 400)
        .padding(.horizontal, 24)
        .padding(.vertical, 32)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dialog")
    }
}

struct MessageDialog<Content: View, Actions: View>: View {
    @Environment(\.stadePalette) private var palette
    var icon: StadeIcon?
    var isDestructive = false
    let title: String
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        DialogCard {
            if let icon {
                Icon(icon, size: 24)
                    .foregroundStyle(isDestructive ? palette.error.color : palette.onSurfaceVariant.color)
                    .accessibilityHidden(true)
            }
            Text(title)
                .typography(.headlineSmall)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(icon == nil ? .leading : .center)
                .frame(maxWidth: .infinity, alignment: icon == nil ? .leading : .center)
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

    func bottomSheet(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> some View) -> some View {
        fullScreenCover(isPresented: isPresented) { BottomSheet(isPresented: isPresented, content: content) }
            .transaction(value: isPresented.wrappedValue) { $0.disablesAnimations = true }
    }

    func confirmation(
        _ title: String, message: String, icon: StadeIcon, isPresented: Binding<Bool>,
        confirm: String, cancel: String, action: @escaping () -> Void
    ) -> some View {
        dialog(isPresented: isPresented) {
            MessageDialog(icon: icon, isDestructive: true, title: title) { Text(message) } actions: {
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
            MessageDialog(icon: .info, title: title) { Text(message) } actions: {
                Button(close) { isPresented.wrappedValue = false }.buttonStyle(.action(.text)).accessibilityIdentifier("dialogClose")
            }
        }
    }
}
