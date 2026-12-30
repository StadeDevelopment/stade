import StadeKit
import StadeUI
import SwiftUI

struct RadarScreen<Own: View>: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    @Environment(\.openURL) private var openURL
    @State private var message: String?
    @State private var showsIntro: Bool
    @State private var adding = false
    @State private var isVisible = false

    let controller: RadarController
    let topClearance: CGFloat
    let bottomClearance: CGFloat
    @Binding var showsSettings: Bool
    @Binding var isInvisible: Bool
    @Binding var suppressesIntro: Bool
    let joined: String?
    let add: (RadarCandidate) async -> String
    let ownAvatar: (CGFloat) -> Own

    init(
        controller: RadarController, isInvisible: Binding<Bool>, suppressesIntro: Binding<Bool>, showsSettings: Binding<Bool>,
        topClearance: CGFloat = 0, bottomClearance: CGFloat = 0, joined: String? = nil,
        add: @escaping (RadarCandidate) async -> String, @ViewBuilder ownAvatar: @escaping (CGFloat) -> Own
    ) {
        self.controller = controller
        self.topClearance = topClearance
        self.bottomClearance = bottomClearance
        _isInvisible = isInvisible
        _suppressesIntro = suppressesIntro
        _showsSettings = showsSettings
        _showsIntro = State(initialValue: !suppressesIntro.wrappedValue)
        self.joined = joined
        self.add = add
        self.ownAvatar = ownAvatar
    }

    private var broadcasts: Bool { !isInvisible && !showsIntro }

    var body: some View {
        ZStack(alignment: .top) {
            palette.background.color.ignoresSafeArea()
            content.padding(.top, topClearance)
            if let message { notice(message).padding(.top, topClearance) }
        }
        .fullScreenCover(isPresented: Binding { hasDialog && !showsSettings } set: { _ in }) {
            ZStack { dialogs }.presentationBackground(.clear)
        }
        .transaction(value: hasDialog) { $0.disablesAnimations = true }
        .onChange(of: joined) { if let joined { message = joined } }
        .sheet(isPresented: $showsSettings) { RadarSettingsSheet(isInvisible: $isInvisible) }
        .onAppear {
            isVisible = true
            if UIApplication.shared.applicationState != .background { controller.attach(broadcasting: broadcasts) }
        }
        .onDisappear {
            isVisible = false
            controller.detach()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in controller.detach() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            if isVisible { controller.attach(broadcasting: broadcasts) }
        }
        .onChange(of: broadcasts) { _, broadcasts in controller.setBroadcasting(broadcasts) }
        .onChange(of: controller.problem) { _, problem in
            guard let problem else { return }
            message = text(for: problem)
            controller.dismissProblem()
        }
        .task(id: message) {
            guard message != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { message = nil }
        }
    }

    @ViewBuilder private var content: some View {
        switch controller.status {
        case .scanning, .starting:
            VStack(spacing: 0) {
                RadarStage(peers: controller.peers, onChoose: controller.connect, ownAvatar: ownAvatar)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                RadarPanel(
                    peers: controller.peers, isDiscoverable: controller.isDiscoverable, isInvisible: isInvisible,
                    bottomClearance: bottomClearance, onChoose: controller.connect
                )
            }
        case .permissionRequired(let denied):
            RadarBlocked(
                title: strings(.radarPermissionTitle), message: strings(.radarPermissionBody), action: strings(.radarGrantAction)
            ) {
                if denied, let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } else { controller.requestAccess() }
            }
            .padding(.bottom, bottomClearance)
        case .bluetoothOff:
            RadarBlocked(
                title: strings(.radarBluetoothOffTitle), message: strings(.radarBluetoothOffBody),
                action: strings(.radarEnableBluetoothAction), resolve: controller.requestAccess
            )
            .padding(.bottom, bottomClearance)
        case .unsupported:
            RadarBlocked(title: strings(.radarUnsupportedTitle), message: strings(.radarUnsupportedBody))
                .padding(.bottom, bottomClearance)
        }
    }

    private var hasDialog: Bool { controller.gate.pending != nil || controller.connecting != nil || controller.candidate != nil || showsIntro }

    @ViewBuilder private var dialogs: some View {
        if let request = controller.gate.pending {
            PlatformDialog(
                title: strings(.radarShareTitle),
                dismiss: .init(title: strings(.notNowAction), identifier: "radarRefuse") { controller.refuseRequest() },
                confirm: .init(title: strings(.radarShareAction), identifier: "radarShare") {
                    Task { await controller.approveRequest() }
                }
            ) {
                Text(strings(.radarShareBody))
                Text(strings(.radarShareAnonymousNote))
            }
            .id(request)
        } else if let connecting = controller.connecting {
            PlatformDialog(
                title: strings(.radarConnectingTo, name(of: connecting.peer)),
                dismiss: .init(title: strings(.cancel), identifier: "radarCancel") { controller.cancelConnecting() }
            ) {
                ProgressView(value: min(max(connecting.progress, 0), 1)).tint(palette.primary.color)
                Text(connecting.progress > 0 ? strings(.radarScanning) : strings(.radarWaitingApproval)).typography(.bodySmall)
            }
        } else if let candidate = controller.candidate {
            PlatformDialog(
                title: strings(.radarConfirmTitle),
                dismiss: .init(title: strings(.notNowAction), identifier: "radarNotNow") { controller.dismissCandidate() },
                confirm: .init(title: strings(.addAction), identifier: "radarAdd") { accept(candidate) },
                onOutsideTap: controller.dismissCandidate
            ) {
                Text(strings(.radarConfirmBody, candidate.nickname))
                identity(candidate.stadeID)
            }
        } else if showsIntro {
            RadarIntro { suppresses in
                if suppresses { suppressesIntro = true }
                showsIntro = false
            }
        }
    }

    private func identity(_ stadeID: String) -> some View {
        HStack(spacing: 12) {
            Icon(.badge, size: 22).foregroundStyle(palette.primary.color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Stade ID").typography(.labelSmall)
                Text(stadeID)
                    .font(.system(.headline, design: .monospaced))
                    .foregroundStyle(palette.onBackground.color)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .accessibilityIdentifier("radarStadeID")
            }
            .environment(\.layoutDirection, .leftToRight)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(palette.surfaceContainerHighest.color, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .typography(.bodySmall)
            .foregroundStyle(palette.onSecondaryContainer.color)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.secondaryContainer.color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .accessibilityIdentifier("radarStatus")
    }

    private func accept(_ candidate: RadarCandidate) {
        guard !adding else { return }
        adding = true
        Task {
            message = await add(candidate)
            controller.dismissCandidate()
            adding = false
        }
    }

    private func name(of peer: RadarPeer) -> String { peer.nickname.isEmpty ? strings(.radarUnknownPeer) : peer.nickname }

    private func text(for problem: RadarProblem) -> String {
        switch problem {
        case .noAnswer: strings(.radarExchangeFailed)
        case .ownInvitation: strings(.selfInviteError)
        case .alreadyAdded(let id): strings(.alreadyAdded, id)
        case .invalid(let failure): strings.message(for: failure)
        }
    }
}

extension AppStrings {
    func message(for failure: InvitationFailure) -> String {
        switch failure {
        case .missingPrefix(let first): self(.inviteMissingPrefix, first)
        case .stadeIDInstead: self(.inviteCodeIsStadeId)
        case .tooShort(let expected, let actual): self(.inviteTooShort, actual, expected)
        case .badMagic: self(.inviteBadMagic)
        case .badVersion(let version): self(.inviteBadVersion, version)
        case .badNickname(let length): self(.inviteBadNickname, length)
        case .badAddresses(let length): self(.inviteBadAddressBlob, length)
        case .classicalSignature: self(.inviteEdVerifyFail)
        case .postQuantumSignature: self(.inviteMlDsaVerifyFail)
        case .trailingBytes(let extra): self(.inviteTrailingBytes, extra)
        }
    }
}

private struct RadarStage<Own: View>: View {
    private static var sweepSeconds: Double { 3.8 }
    private static var pulseSeconds: Double { 2.6 }

    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let peers: [RadarPeer]
    let onChoose: (RadarPeer) -> Void
    let ownAvatar: (CGFloat) -> Own

    var body: some View {
        GeometryReader { proxy in
            let side = max(min(proxy.size.width, proxy.size.height), 220)
            ZStack {
                TimelineView(.animation(paused: reduceMotion)) { context in
                    Canvas { canvas, size in draw(in: canvas, size, at: context.date.timeIntervalSinceReferenceDate) }
                }
                .accessibilityHidden(true)
                ownAvatar(min(max(side * 0.19, 42), 72))
                ForEach(peers) { peer in
                    let angle = Angle.degrees(peer.angle).radians
                    let reach = side / 2 * peer.distance
                    Button { onChoose(peer) } label: {
                        PlatformAvatar(name: peer.nickname.isEmpty ? "?" : peer.nickname, size: 44, paletteIndex: peer.paletteIndex)
                    }
                    .buttonStyle(StadePressStyle())
                    .accessibilityLabel(peer.nickname.isEmpty ? strings(.radarUnknownPeer) : peer.nickname)
                    .offset(x: cos(angle) * reach, y: sin(angle) * reach)
                }
            }
            .frame(width: side, height: side)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .clipped()
    }

    private func draw(in canvas: GraphicsContext, _ size: CGSize, at time: Double) {
        let radius = min(size.width, size.height) / 2
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        let stroke = radius * 0.006 + 1
        func circle(_ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2))
        }
        for index in 0..<4 {
            canvas.stroke(
                circle(radius * CGFloat(index + 1) / 4),
                with: .color(palette.onSurfaceVariant.color.opacity(0.26 - Double(index) * 0.045)), lineWidth: stroke
            )
        }
        guard !reduceMotion else { return }
        let pulse = (time / Self.pulseSeconds).truncatingRemainder(dividingBy: 1)
        canvas.stroke(circle(radius * pulse), with: .color(palette.primary.color.opacity((1 - pulse) * 0.35)), lineWidth: stroke * 1.6)
        let turn = (time / Self.sweepSeconds).truncatingRemainder(dividingBy: 1) * 360
        let accent = palette.primary.color
        var wedge = Path()
        wedge.move(to: middle)
        wedge.addArc(center: middle, radius: radius, startAngle: .degrees(turn), endAngle: .degrees(turn + 90), clockwise: false)
        wedge.closeSubpath()
        let gradient = Gradient(stops: [
            .init(color: accent.opacity(0), location: 0), .init(color: accent.opacity(0.2), location: 0.16),
            .init(color: accent.opacity(0), location: 0.25), .init(color: accent.opacity(0), location: 1)
        ])
        canvas.fill(wedge, with: .conicGradient(gradient, center: middle, angle: .degrees(turn)))
    }
}

private struct RadarPanel: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    let peers: [RadarPeer]
    let isDiscoverable: Bool
    let isInvisible: Bool
    let bottomClearance: CGFloat
    let onChoose: (RadarPeer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(peers.isEmpty ? strings(.radarScanning) : strings(.radarNearbyCount, peers.count))
                    .typography(.titleSmall)
                    .foregroundStyle(palette.onBackground.color)
                    .accessibilityIdentifier("radarCount")
                Spacer(minLength: 8)
                if peers.isEmpty { ProgressView().controlSize(.small).accessibilityHidden(true) }
            }
            Text(presence).typography(.bodySmall).padding(.top, 4).accessibilityIdentifier("radarPresence")
            if peers.isEmpty {
                Text(strings(.radarEmptyBody)).typography(.bodySmall).padding(.top, 12)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) { ForEach(peers) { row($0) } }
                }
                .frame(maxHeight: min(CGFloat(peers.count) * 64, 220))
                .padding(.top, 12)
            }
        }
        .foregroundStyle(palette.onSurfaceVariant.color)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 16, leading: 18, bottom: 16 + bottomClearance, trailing: 18))
        .background(PlatformTone.surfaceLow, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 10)
    }

    private var presence: String {
        if isInvisible { return strings(.radarGhostActive) }
        return isDiscoverable ? strings(.radarAnonymousActive) : strings(.radarNotDiscoverable)
    }

    private func row(_ peer: RadarPeer) -> some View {
        Button { onChoose(peer) } label: {
            HStack(spacing: 12) {
                PlatformAvatar(name: peer.nickname.isEmpty ? "?" : peer.nickname, size: 40, paletteIndex: peer.paletteIndex)
                VStack(alignment: .leading, spacing: 0) {
                    Text(peer.nickname.isEmpty ? strings(.radarUnknownPeer) : peer.nickname)
                        .typography(.bodyLarge, weight: .medium)
                        .foregroundStyle(palette.onBackground.color)
                        .lineLimit(1)
                    Text(proximity(peer)).typography(.bodySmall)
                }
                Spacer(minLength: 0)
                Icon(.personAdd, size: 22).foregroundStyle(palette.primary.color).accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(StadePressStyle())
        .accessibilityHint(strings(.addAction))
        .accessibilityIdentifier("radarPeer")
    }

    private func proximity(_ peer: RadarPeer) -> String {
        switch peer.proximity {
        case .near: strings(.radarProximityNear)
        case .medium: strings(.radarProximityMedium)
        case .far: strings(.radarProximityFar)
        }
    }
}

private struct RadarBlocked: View {
    @Environment(\.stadePalette) private var palette
    let title: String
    let message: String
    var action: String?
    var resolve: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            Icon(.bluetoothSearching, size: 40)
                .foregroundStyle(palette.primary.color)
                .frame(width: 92, height: 92)
                .background(palette.surfaceContainerHighest.color, in: Circle())
                .accessibilityHidden(true)
            Text(title).typography(.titleMedium).foregroundStyle(palette.onBackground.color).padding(.top, 20)
            Text(message).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color).padding(.top, 8)
            if let action {
                Button(action: resolve) {
                    Text(action)
                        .typography(.titleSmall)
                        .foregroundStyle(palette.onSecondaryContainer.color)
                        .padding(.horizontal, 24)
                        .frame(minHeight: 44)
                        .background(palette.secondaryContainer.color, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(StadePressStyle())
                .accessibilityIdentifier("radarResolve")
                .padding(.top, 24)
            }
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct RadarIntro: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    @State private var suppresses = false
    let onDone: (Bool) -> Void

    var body: some View {
        PlatformDialog(
            title: strings(.radarIntroTitle), icon: .bluetoothSearching,
            confirm: .init(title: strings(.radarIntroAction), identifier: "radarStart") { onDone(suppresses) },
            onOutsideTap: { onDone(suppresses) }
        ) {
            Text(strings(.radarIntroBody))
            point(.wifiTethering, .radarIntroStepOne)
            point(.personAdd, .radarIntroStepTwo)
            point(.lock, .radarIntroStepThree)
            Button { suppresses.toggle() } label: {
                HStack(spacing: 10) {
                    Image(systemName: suppresses ? "checkmark.square.fill" : "square").font(.system(size: 20))
                        .foregroundStyle(palette.primary.color)
                    Text(strings(.radarIntroDontShowAgain)).typography(.bodySmall).foregroundStyle(palette.onBackground.color)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(suppresses ? .isSelected : [])
            .accessibilityIdentifier("radarDontShowAgain")
        }
    }

    private func point(_ icon: StadeIcon, _ text: AppText) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Icon(icon, size: 18).foregroundStyle(palette.primary.color).accessibilityHidden(true)
            Text(strings(text)).typography(.bodySmall)
        }
    }
}

private struct RadarSettingsSheet: View {
    @Environment(\.appStrings) private var strings
    @Environment(\.stadePalette) private var palette
    @Binding var isInvisible: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(strings(.radarSettingsTitle)).typography(.titleLarge).foregroundStyle(palette.onBackground.color)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 10)
                row(
                    .noAccounts, .radarAnonymousTitle, isInvisible ? .radarAnonymousLockedBody : .radarAnonymousBody,
                    isOn: .constant(true), isEnabled: false
                )
                row(.visibilityOff, .radarGhostTitle, .radarGhostBody, isOn: $isInvisible, isEnabled: true)
            }
            .padding(EdgeInsets(top: 28, leading: 20, bottom: 28, trailing: 20))
        }
        .background(PlatformTone.surfaceLow)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .environment(\.layoutDirection, strings.isRightToLeft ? .rightToLeft : .leftToRight)
    }

    private func row(_ icon: StadeIcon, _ title: AppText, _ message: AppText, isOn: Binding<Bool>, isEnabled: Bool) -> some View {
        HStack(spacing: 14) {
            Icon(icon, size: 20)
                .foregroundStyle(palette.primary.color)
                .frame(width: 40, height: 40)
                .background(palette.surfaceContainerHighest.color, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(strings(title)).typography(.bodyLarge, weight: .medium).foregroundStyle(palette.onBackground.color)
                Text(strings(message)).typography(.bodySmall).foregroundStyle(palette.onSurfaceVariant.color)
            }
            Spacer(minLength: 0)
            Toggle(strings(title), isOn: isOn).labelsHidden().toggleStyle(TrackToggleStyle()).accessibilityIdentifier("\(title)")
        }
        .padding(.vertical, 12)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.6)
    }
}
