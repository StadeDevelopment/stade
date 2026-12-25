import StadeKit
import StadeUI
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isSceneCaptured) private var isCaptured
    @Environment(\.stadePalette) private var palette

    var body: some View {
        @Bindable var model = model
        ZStack {
            palette.background.color.ignoresSafeArea()
            stage
            if isCaptured { captureCover }
        }
        .tint(palette.primary.color)
        .font(StadeFont.body)
        .foregroundStyle(palette.onBackground.color)
        .sensoryFeedback(.success, trigger: model.copies)
        .sensoryFeedback(trigger: model.stage) { _, stage in stage == .unlocked ? .success : nil }
        .sensoryFeedback(trigger: model.unlockMessage) { _, message in message == nil ? nil : .error }
        .alert(model.strings(.operationFailed), isPresented: $model.showsFailure) {
            Button(model.strings(.close), role: .cancel) {}
        }
    }

    @ViewBuilder private var stage: some View {
        switch model.stage {
        case .loading: ProgressView().accessibilityLabel(model.strings(.loading))
        case .onboarding: OnboardingScreen()
        case .locked: LockScreen()
        case .unlocked: HomeView()
        case .unreadable: ProblemScreen(title: .unreadableTitle, message: .unreadableBody, offersReset: true)
        case .unavailable: ProblemScreen(title: .storageFailedTitle, message: .storageFailedBody, offersReset: false)
        }
    }

    private var captureCover: some View {
        ZStack {
            StadePrivacyCover(mark: .stade)
            Text(model.strings(.screenCaptured)).padding(.top, 180).padding(.horizontal, 32)
        }
        .multilineTextAlignment(.center)
    }
}

struct ProblemScreen: View {
    @Environment(AppModel.self) private var model
    let title: TextKey
    let message: TextKey
    let offersReset: Bool

    var body: some View {
        VStack {
            StadeEmptyState(systemImage: "exclamationmark.lock.fill", title: model.strings(title), message: model.strings(message))
            Button(model.strings(.tryAgain)) { Task { await model.open() } }
                .buttonStyle(StadeFilledButtonStyle())
                .padding(24)
            if offersReset { ResetButton(title: .resetAndWipe) }
        }
        .frame(maxWidth: 480)
    }
}

struct ResetButton: View {
    @Environment(AppModel.self) private var model
    @State private var confirms = false
    let title: TextKey

    var body: some View {
        Button { confirms = true } label: { Text(model.strings(title)).tapArea() }
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("reset")
            .alert(model.strings(.resetAndWipe), isPresented: $confirms) {
                Button(model.strings(.resetAndWipe), role: .destructive) { Task { await model.wipe() } }
                Button(model.strings(.cancel), role: .cancel) {}
            } message: {
                Text(model.strings(.resetBody))
            }
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            ChatsScreen()
                .tabItem { Label(model.strings(.tabChats), systemImage: "bubble.left.and.bubble.right.fill") }
                .badge(model.snapshot.unread)
                .tag(AppModel.Tab.chats)
            AddContactScreen()
                .tabItem { Label(model.strings(.tabAdd), systemImage: "person.badge.plus") }
                .tag(AppModel.Tab.add)
            SettingsScreen()
                .tabItem { Label(model.strings(.tabSettings), systemImage: "gearshape.fill") }
                .tag(AppModel.Tab.settings)
        }
    }
}
