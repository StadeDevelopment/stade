import StadeKit
import SwiftUI
import UIKit
import XCTest
@testable import Stade

@MainActor
final class WideLayoutTests: XCTestCase {
    private var model: AppModel!
    private var window: UIWindow!

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stade-" + UUID().uuidString)
        model = AppModel(
            directory: { directory }, deviceSecret: MemoryDeviceSecret(), biometrics: MemoryBiometricVault(),
            defaults: UserDefaults(suiteName: "stade-tests-" + UUID().uuidString)!
        )
        await model.open()
        await model.create(pin: SyntheticPins().current, nickname: "Synthetic")
        await model.perform { try await $0.chooseOfficialStadium(false) }
        for name in ["Deniz", "Bora"] {
            _ = await model.accept(try Invitation.create(owner: .generate(nickname: name, createdAt: 0), addresses: []), alias: "")
        }
        let id = try XCTUnwrap(model.snapshot.chats.first { $0.nickname == "Bora" }?.id)
        _ = await model.send("Synthetic", to: id)
        let first = await model.perform { try await $0.messages(with: id) }?.first
        _ = await model.send("Synthetic answer", to: id, replyingTo: first?.id)
        await model.perform { try await $0.react(with: "👍", to: first?.id ?? "", in: id) }
    }

    override func tearDown() async throws {
        window?.isHidden = true
        await model.wipe()
    }

    private func show(width: CGFloat, height: CGFloat, _ sizeClass: UIUserInterfaceSizeClass, _ direction: LayoutDirection = .leftToRight) throws -> [UIViewController] {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let root = UIHostingController(rootView: RootView().environment(model).environment(\.layoutDirection, direction))
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.traitOverrides.horizontalSizeClass = sizeClass
        window.rootViewController = root
        window.isHidden = false
        settle()
        return controllers(from: root)
    }

    private func settle() {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
    }

    private func controllers(from controller: UIViewController) -> [UIViewController] {
        [controller] + controller.children.flatMap(controllers) + (controller.presentedViewController.map(controllers) ?? [])
    }

    private func capture(_ name: String) {
        let image = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "stade-wide-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testRegularWidthShowsTheListBesideTheConversation() throws {
        let id = try XCTUnwrap(model.snapshot.chats.first { $0.nickname == "Bora" }?.id)
        for (name, width, height) in [("landscape", 1194.0, 834.0), ("portrait", 834.0, 1194.0)] {
            model.tab = .chats
            model.chatPath = []
            XCTAssertFalse(isStacked(try show(width: width, height: height, .regular)))
            capture(name + "-chats")
            model.chatPath = [id]
            settle()
            capture(name + "-conversation")
            XCTAssertFalse(isStacked(controllers(from: try XCTUnwrap(window.rootViewController))))
            for (route, title) in [(Route.settings, "settings"), (.security, "security"), (.profile(id), "contact")] {
                model.show(route)
                settle()
                capture(name + "-" + title)
            }
            model.show(nil)
            model.tab = .add
            settle()
            capture(name + "-add")
            window.isHidden = true
        }
    }

    func testTheOriginalWidthDecidesBetweenOneAndTwoPanels() throws {
        for (width, stacked) in [(402.0, true), (599.0, true), (600.0, false), (744.0, false), (1024.0, false)] {
            XCTAssertEqual(isStacked(try show(width: width, height: 900, width < 700 ? .compact : .regular)), stacked, "\(width)")
            window.isHidden = true
        }
    }

    func testScreensInARightToLeftLayout() throws {
        let id = try XCTUnwrap(model.snapshot.chats.first { $0.nickname == "Bora" }?.id)
        for (name, width, height, sizeClass) in [("phone", 402.0, 874.0, UIUserInterfaceSizeClass.compact), ("tablet", 1194.0, 834.0, .regular)] {
            model.show(nil)
            _ = try show(width: width, height: height, sizeClass, .rightToLeft)
            capture("rtl-" + name + "-chats")
            for (route, title) in [(Route.chat(id), "conversation"), (.settings, "settings"), (.profile(id), "contact")] {
                model.show(route)
                settle()
                capture("rtl-" + name + "-" + title)
                XCTAssertEqual(model.path, [route])
            }
            window.isHidden = true
        }
    }

    func testOnlyScrollingPastTheEndCountsAsAPull() {
        func distance(_ offset: CGFloat, content: CGFloat) -> CGFloat {
            PullObserver.distance(offset: offset, height: 600, content: content, top: 0, bottom: 0)
        }
        XCTAssertEqual(distance(0, content: 400), 0)
        XCTAssertEqual(distance(90, content: 400), 90)
        XCTAssertEqual(distance(400, content: 1000), 0)
        XCTAssertEqual(distance(100, content: 1000), 0)
        XCTAssertEqual(distance(490, content: 1000), 90)
        XCTAssertEqual(distance(-80, content: 400), 0)
    }

    private func isStacked(_ controllers: [UIViewController]) -> Bool { controllers.contains { $0 is UINavigationController } }

    func testTheOpenConversationSurvivesANarrowWindow() throws {
        let id = try XCTUnwrap(model.snapshot.chats.first?.id)
        model.chatPath = [id]
        _ = try show(width: 1194, height: 834, .regular)
        window.traitOverrides.horizontalSizeClass = .compact
        window.frame.size.width = 402
        settle()
        XCTAssertEqual(model.chatPath, [id])
        capture("narrow")
        let titles = controllers(from: try XCTUnwrap(window.rootViewController)).compactMap(\.navigationItem.title)
        XCTAssertTrue(titles.contains(model.snapshot.chats[0].nickname), "\(titles)")
        window.traitOverrides.horizontalSizeClass = .regular
        window.frame.size.width = 1194
        settle()
        XCTAssertEqual(model.chatPath, [id])
    }
}
