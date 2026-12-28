import SwiftUI
import XCTest
@testable import Sappho

/// The full player lies over the app without being a sheet. VoiceOver must
/// not find it while it is closed, nor what is behind it while it is open.
/// (UI tests cannot tell: they list hidden elements too.)
@MainActor
final class PlayerAccessibilityTests: XCTestCase {
    private var window: UIWindow!
    private let player = AudioPlayerService()

    override func setUp() async throws {
        VoiceOverTree.enable()
        let auth = AuthRepository()
        let api = SapphoAPI(authRepository: auth)
        UITestBookshelf.apply(authRepository: auth, audioPlayer: player)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first { $0 is UIWindowScene } as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: MainView()
            .environment(auth)
            .environment(player)
            .environment(PhoneNotifications(api: api, authRepository: auth))
            .environment(\.sapphoAPI, api))
        window.isHidden = false
    }

    override func tearDown() async throws {
        window.isHidden = true
        window = nil
        URLProtocol.unregisterClass(UITestBookshelfServer.self)
    }

    func testClosedPlayerIsNotFound() async {
        await waitFor("Library", present: true)
        XCTAssertNil(element("Minimize player"))
        XCTAssertNotNil(element("Now playing: The Lantern Keeper, by Mara Ellison"))
    }

    func testOpenPlayerHidesTheAppAndClosesWithEscape() async {
        await waitFor("Library", present: true)
        player.showFullPlayer = true
        await waitFor("Minimize player", present: true)
        XCTAssertNil(element("Library"))
        XCTAssertNil(element("Now playing: The Lantern Keeper, by Mara Ellison"))

        XCTAssertTrue(VoiceOverTree.escape(in: window))
        await waitFor("Library", present: true)
        XCTAssertFalse(player.showFullPlayer)
    }

    func testSwipesChangePositionAndSpeed() async {
        let speed = player.playbackSpeed
        player.playbackSpeed = 1
        defer { player.setPlaybackSpeed(speed) }
        player.showFullPlayer = true
        await waitFor("Playback speed", present: true)
        XCTAssertEqual(element("Chapter position")?.accessibilityValue, "12 minutes of 30 minutes")

        element("Playback speed")?.accessibilityIncrement()
        XCTAssertEqual(player.playbackSpeed, 1.25)
        element("Playback speed")?.accessibilityDecrement()
        XCTAssertEqual(player.playbackSpeed, 1)
    }

    private func element(_ label: String) -> NSObject? {
        VoiceOverTree.elements(in: window).first { $0.accessibilityLabel == label }
    }

    private func waitFor(_ label: String, present: Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<100 where (element(label) != nil) != present {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(element(label) != nil, present, label, file: file, line: line)
    }
}

/// The elements VoiceOver would stop at.
@MainActor
private enum VoiceOverTree {
    /// SwiftUI builds its elements only once something asks for accessibility.
    static func enable() {
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        guard let library = dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return }
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1)
    }

    static func elements(in object: NSObject) -> [NSObject] {
        if object.accessibilityElementsHidden || (object as? UIView)?.isHidden == true { return [] }
        if object.isAccessibilityElement { return [object] }
        return children(of: object).flatMap(elements)
    }

    /// As VoiceOver does it: the innermost one that handles the gesture.
    static func escape(in object: NSObject) -> Bool {
        if object.accessibilityElementsHidden { return false }
        return children(of: object).contains { escape(in: $0) } || object.accessibilityPerformEscape()
    }

    private static func children(of object: NSObject) -> [NSObject] {
        if let elements = object.accessibilityElements as? [NSObject], !elements.isEmpty { return elements }
        let count = object.accessibilityElementCount()
        if count != NSNotFound, count > 0 {
            return (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
        }
        return (object as? UIView)?.subviews ?? []
    }
}
