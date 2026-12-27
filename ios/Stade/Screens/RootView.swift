import StadeKit
import StadeUI
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette

    var body: some View {
        @Bindable var model = model
        ZStack {
            palette.background.color.ignoresSafeArea()
            stage
        }
        .tint(palette.primary.color)
        .typography(.bodyMedium)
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
        case .unlocked: HomeView().officialStadiumQuestion()
        case .unreadable: ProblemScreen(title: .unreadableTitle, message: .unreadableBody, offersReset: true)
        case .unavailable: ProblemScreen(title: .storageFailedTitle, message: .storageFailedBody, offersReset: false)
        }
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
                .buttonStyle(.action())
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
        Button(model.strings(title)) { confirms = true }
            .buttonStyle(.action(.text))
            .accessibilityIdentifier("reset")
            .confirmation(
                model.strings(.resetTitle), message: model.strings(.resetBody), icon: .warningAmber,
                isPresented: $confirms, confirm: model.strings(.resetAndWipe), cancel: model.strings(.cancel)
            ) { Task { await model.wipe() } }
    }
}

struct HomeView: View {
    static let twoPanelWidth: CGFloat = 600

    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width >= Self.twoPanelWidth { TwoPanelLayout() } else { PhoneLayout() }
        }
        .modifier(MyProfileHost())
        .information(
            model.strings(.backupRestoreTitle), message: model.strings(.backupRestoredNoOnion),
            isPresented: Binding { model.restoredWithoutOnion } set: { model.restoredWithoutOnion = $0 }, close: model.strings(.understood)
        )
        .task { await model.deliverScheduledMessages() }
    }
}

struct PhoneLayout: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            ZStack {
                switch model.tab {
                case .chats: ContactsScreen()
                case .add: CreationScreen(creation: model.creation)
                case .radar: RadarTab()
                }
                VStack {
                    Spacer()
                    HomeActionBar()
                }
                .ignoresSafeArea(.keyboard)
            }
            .onChange(of: model.path, initial: true) { _, path in
                guard path.contains(.radar) else { return }
                model.path = []
                model.tab = .radar
            }
            .toolbar(.hidden, for: .navigationBar)
            .background { SwipeBack() }
            .modifier(IncomingInvites())
            .navigationDestination(for: Route.self) { route in
                RouteScreen(route: route).toolbar(.hidden, for: .navigationBar)
            }
        }
    }
}

struct RouteScreen: View {
    @Environment(AppModel.self) private var model
    let route: Route
    var isPanel = false

    var body: some View {
        switch route {
        case .chat(let id, let message): ConversationScreen(contactID: id, isPanel: isPanel, target: message)
        case .archive: ContactsScreen(isArchive: true)
        case .profile(let id): ContactScreen(contactID: id)
        case .radar: RadarTab(isPanel: isPanel)
        case .stadey: StadeyRoute()
        case .starred: StarredScreen()
        case .archiveSettings: ArchiveSettingsScreen()
        case .settings: SettingsScreen()
        case .theme: ThemeScreen()
        case .language: LanguageScreen()
        case .transports: TransportsScreen()
        case .security: SecurityScreen()
        case .changePin: NewPinScreen(purpose: .unlock)
        case .duressPin: NewPinScreen(purpose: .duress)
        case .biometrics: BiometricScreen()
        case .about: AboutScreen()
        case .licenses: LicensesScreen()
        case .groupMembers(let id): GroupMembersScreen(groupID: id)
        case .stadiumInfo(let id): StadiumInfoScreen(stadiumID: id)
        case .manageStadium(let id): ManageStadiumScreen(stadiumID: id)
        case .group(let id, let message): GroupScreen(groupID: id, isPanel: isPanel, target: message)
        case .stadium(let id, let message): StadiumScreen(stadiumID: id, isPanel: isPanel, target: message)
        }
    }
}

private struct SwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            navigationController?.interactivePopGestureRecognizer?.delegate = self
            navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }
    }
}
