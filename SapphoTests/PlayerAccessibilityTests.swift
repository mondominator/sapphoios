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

    func testSwipesMoveThePositionAndAddUp() async {
        player.showFullPlayer = true
        await waitFor("Chapter position", present: true)
        // Chapter 9 starts at 14,400; a swipe is one minute.
        element("Chapter position")?.accessibilityIncrement()
        await waitForPosition(15_180)

        // Faster than the player seeks and the screen redraws.
        let slider = element("Chapter position")
        slider?.accessibilityIncrement()
        slider?.accessibilityIncrement()
        slider?.accessibilityIncrement()
        await waitForPosition(15_360)
        slider?.accessibilityDecrement()
        slider?.accessibilityDecrement()
        await waitForPosition(15_240)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(element("Chapter position")?.accessibilityValue, "14 minutes of 30 minutes")
    }

    func testSwipeDoesNothingWhileTheLengthIsUnknown() async {
        let chapter = Chapter(id: 4711, audiobookId: 1, chapterNumber: 1, startTime: 14_400, duration: nil, title: nil)
        player.duration = 0
        for current in [chapter, nil] {
            let label = current == nil ? "Playback position" : "Chapter position"
            player.currentChapter = current
            for isOpen in [false, true] {
                player.showFullPlayer = isOpen
                await waitFor("Minimize player", present: isOpen)
                await waitFor(label, present: true)
                element(label)?.accessibilityIncrement()
                element(label)?.accessibilityDecrement()
                try? await Task.sleep(for: .milliseconds(200))
                XCTAssertEqual(player.position, 15_120, "\(label), player open: \(isOpen)")
            }
        }
    }

    func testChapterWithoutTitleIsNamedByItsPlace() async {
        let chapters = (0..<3).map {
            Chapter(id: 4711 + $0, audiobookId: 1, chapterNumber: $0, startTime: Double($0) * 60, duration: 60, title: nil)
        }
        window.rootViewController = UIHostingController(rootView: ChaptersSheet(chapters: chapters, currentChapter: nil) { _ in })
        await waitFor("Chapter 2, 1 minute", present: true)
    }

    private func waitForPosition(_ position: TimeInterval, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<40 where player.position != position {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(player.position, position, file: file, line: line)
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
