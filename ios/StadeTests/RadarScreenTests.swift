import StadeUI
import SwiftUI
import Testing
import UIKit
@testable import Stade
@testable import StadeKit

@MainActor
final class QuietRadio: RadarRadio {
    weak var delegate: (any RadarRadioDelegate)?
    var status: RadarStatus
    private(set) var isBroadcasting = false
    private(set) var isScanning = false

    init(_ status: RadarStatus) { self.status = status }

    func turnOn(asking: Bool) {}
    func startScanning() { isScanning = true }
    func stopScanning() { isScanning = false }
    func startBroadcasting() {
        guard !isBroadcasting else { return }
        isBroadcasting = true
        delegate?.radioIsBroadcasting(true)
    }
    func stopBroadcasting() {
        isBroadcasting = false
        delegate?.radioIsBroadcasting(false)
    }
    func connect(to id: UUID) async throws -> any RadarConnection {
        try await Task.sleep(for: .seconds(3600))
        throw RadarFetchFailure.unreachable
    }
}

struct EmptyDirectory: RadarDirectory {
    func radarKeys() async throws -> RadarKeys { RadarKeys(own: Data(count: 32), contacts: []) }
    func radarInvitation(addresses: [String]) async throws -> Data { Data([1]) }
    func examine(radarInvitation: Data) async throws -> RadarCandidate { throw RadarProblem.ownInvitation }
    func noteRadarInviteServed() async {}
    func radarBroadcastingChanged(_ active: Bool) async {}
}

@MainActor
struct Snapshotter {
    let window: UIWindow

    init(_ view: some View, dark: Bool = false) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.rootViewController = UIHostingController(rootView: view)
        window.windowLevel = .normal + 1
        window.isHidden = false
    }

    func record(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(400))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        Attachment.record(try #require(image.pngData()), named: "stade-\(name).png")
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }
}

@MainActor
@Observable
private final class RadarPlace {
    var tab = 0
    var path = [Int]()
}

private struct RadarPlaces<Screen: View>: View {
    @Bindable var place: RadarPlace
    let screen: Screen

    var body: some View {
        TabView(selection: $place.tab) {
            NavigationStack(path: $place.path) {
                screen.navigationDestination(for: Int.self) { _ in Text(verbatim: "covered") }
            }
            .tabItem { Text(verbatim: "Radar") }
            .tag(0)
            Text(verbatim: "other").tabItem { Text(verbatim: "Other") }.tag(1)
        }
    }
}

@MainActor
@Suite(.serialized)
struct RadarScreenTests {
    private func tell(_ name: Notification.Name) { NotificationCenter.default.post(name: name, object: UIApplication.shared) }

    private func reaches(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<300 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private func screen(_ controller: RadarController, showsIntro: Bool = false, locale: AppLocale = .english) -> some View {
        RadarScreen(
            controller: controller, isInvisible: .constant(false), suppressesIntro: .constant(!showsIntro),
            showsSettings: .constant(false), add: { _ in "" }
        ) { PlatformAvatar(name: "Ada", size: $0) }
        .appLocale(locale)
    }

    @Test func theScreenStartsAndStopsTheRadio() async throws {
        let radio = QuietRadio(.scanning)
        let controller = RadarController(radio: radio, directory: EmptyDirectory())
        let shown = try Snapshotter(screen(controller))
        try await shown.record("radar-empty")
        #expect(radio.isScanning && radio.isBroadcasting)
        var manufacturer = RadarProtocol.manufacturer + Data([0x53, 3, 4, 1, 2, 3, 4])
        manufacturer.append(Data("Bora".utf8))
        controller.radioSaw(UUID(), manufacturerData: manufacturer, signal: -52)
        controller.radioSaw(UUID(), manufacturerData: nil, signal: -78)
        try await shown.record("radar-people")
        controller.radioRead(.info, offset: 0, from: UUID()) { _ in }
        #expect(controller.gate.pending != nil)
        try await shown.record("radar-share")
        controller.refuseRequest()
        controller.connect(to: try #require(controller.peers.first))
        try await shown.record("radar-connecting")
        shown.close()
        controller.detach()
        #expect(!radio.isScanning && !radio.isBroadcasting)
    }

    @Test(arguments: [false, true]) func aHiddenScreenStaysQuietWhenTheAppReturns(pushed: Bool) async throws {
        let radio = QuietRadio(.scanning)
        let controller = RadarController(radio: radio, directory: EmptyDirectory())
        let place = RadarPlace()
        let shown = try Snapshotter(RadarPlaces(place: place, screen: screen(controller)))
        defer {
            shown.close()
            controller.detach()
        }
        #expect(try await reaches { radio.isScanning && radio.isBroadcasting })
        tell(UIApplication.didEnterBackgroundNotification)
        #expect(!radio.isScanning && !radio.isBroadcasting)
        tell(UIApplication.willEnterForegroundNotification)
        #expect(radio.isScanning && radio.isBroadcasting)
        if pushed { place.path = [1] } else { place.tab = 1 }
        #expect(try await reaches { !radio.isScanning && !radio.isBroadcasting })
        try await Task.sleep(for: .seconds(1))
        tell(UIApplication.didEnterBackgroundNotification)
        tell(UIApplication.willEnterForegroundNotification)
        #expect(!radio.isScanning && !radio.isBroadcasting)
        if pushed { place.path = [] } else { place.tab = 0 }
        #expect(try await reaches { radio.isScanning && radio.isBroadcasting })
    }

    @Test func theIntroKeepsTheDeviceQuiet() async throws {
        let radio = QuietRadio(.scanning)
        let controller = RadarController(radio: radio, directory: EmptyDirectory())
        let shown = try Snapshotter(screen(controller, showsIntro: true, locale: .arabic), dark: true)
        try await shown.record("radar-intro-arabic")
        #expect(radio.isScanning && !radio.isBroadcasting)
        shown.close()
        controller.detach()
    }

    @Test func missingPermissionIsExplained() async throws {
        let radio = QuietRadio(.permissionRequired(denied: false))
        let controller = RadarController(radio: radio, directory: EmptyDirectory())
        let shown = try Snapshotter(screen(controller, locale: .turkish))
        try await shown.record("radar-permission-turkish")
        #expect(!radio.isScanning && !radio.isBroadcasting)
        shown.close()
        controller.detach()
    }

    @Test func theRealRadioReportsTheSimulatorHonestly() {
        #expect(BluetoothRadio().status != .scanning)
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") as? String != nil)
        #expect(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") == nil)
    }
}
