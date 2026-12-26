import XCTest
@testable import Sappho

private func bell(_ id: Int, read: Bool = false, type: String = "wishlist_added", metadata: String? = nil) -> NotificationItem {
    NotificationItem(id: id, type: type, title: "Title \(id)", message: "Message \(id)", metadata: metadata,
                     createdAt: "2026-12-26 10:00:00", isRead: read ? 1 : 0)
}

final class NotificationDigestTests: XCTestCase {
    func testOneIsShownAsItIs() {
        let digest = NotificationDigest([bell(8), bell(7), bell(6)], since: 7)
        XCTAssertEqual(digest?.title, "Title 8")
        XCTAssertEqual(digest?.lines, ["Message 8"])
        XCTAssertEqual(digest?.target, .wishlist)
    }

    func testSeveralAreOneWithTheLatestLines() {
        let digest = NotificationDigest((1...9).map { bell($0) }, since: 2)
        XCTAssertEqual(digest?.title, "7 new notifications")
        XCTAssertEqual(digest?.lines, ["Message 9", "Message 8", "Message 7", "Message 6"])
        XCTAssertEqual(digest?.ids, [9, 8, 7, 6, 5, 4, 3])
        XCTAssertNil(digest?.target)
    }

    func testThereMayBeMoreThanACheckAsksFor() {
        XCTAssertEqual(NotificationDigest((1...NotificationDigest.limit).map { bell($0) }, since: 0)?.title, "20+ new notifications")
    }

    func testReadAndKnownOnesAreNoNews() {
        XCTAssertNil(NotificationDigest([], since: 8))
        XCTAssertNil(NotificationDigest([bell(9, read: true), bell(8)], since: 8))
        XCTAssertEqual(NotificationDigest([bell(9, read: true), bell(8)], since: 7)?.ids, [8])
    }

    func testDoneWhenNothingIsLeftToRead() {
        let items = [bell(9, read: true), bell(8), bell(5, read: true)]
        XCTAssertTrue(NotificationDigest.isDone([9], items: items, limit: 20))
        XCTAssertFalse(NotificationDigest.isDone([9, 8], items: items, limit: 20))
        // Deleted, or hidden by now
        XCTAssertTrue(NotificationDigest.isDone([7], items: items, limit: 20))
        // Older than what was asked for: nobody knows
        XCTAssertFalse(NotificationDigest.isDone([4], items: items, limit: 3))
        XCTAssertTrue(NotificationDigest.isDone([4], items: items, limit: 4))
    }
}

@MainActor
private final class FakePhone: PhoneNotificationSystem {
    var allowed = true
    var onScreen: [(id: String, body: String, userInfo: [AnyHashable: Any])] = []
    var isScheduled = false

    var texts: [String] { onScreen.map(\.body) }

    func isAllowed() async -> Bool { allowed }
    func requestPermission() async -> Bool { allowed }
    func show(id: String, title: String, body: String, userInfo: [String: Any]) async {
        onScreen.append((id, body, userInfo))
    }
    func shown() async -> [(id: String, userInfo: [AnyHashable: Any])] { onScreen.map { ($0.id, $0.userInfo) } }
    func remove(_ ids: [String]) { onScreen.removeAll { ids.contains($0.id) } }
    func removeAll() { onScreen = [] }
    func scheduleCheck() { isScheduled = true }
    func cancelCheck() { isScheduled = false }
}

@MainActor
final class PhoneNotificationsTests: XCTestCase {
    private let server = URL(string: "https://books.example")!
    private let suite = "PhoneNotificationsTests"
    private var auth: AuthRepository!
    private var api: SapphoAPI!
    private var system: FakePhone!
    private var defaults: UserDefaults!
    private var phone: PhoneNotifications!

    override func setUp() async throws {
        MockURLProtocol.reset()
        auth = AuthRepository()
        auth.clear()
        signIn(1)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        api = SapphoAPI(authRepository: auth, session: URLSession(configuration: config))
        system = FakePhone()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        phone = newProcess()
    }

    override func tearDown() async throws {
        auth.clear()
        MockURLProtocol.reset()
        defaults.removePersistentDomain(forName: suite)
    }

    private func newProcess() -> PhoneNotifications {
        PhoneNotifications(api: api, authRepository: auth, system: system, defaults: defaults)
    }

    private func signIn(_ id: Int, refreshToken: String? = "refresh") {
        let user = try! JSONDecoder().decode(LoginUser.self, from: Data(#"{"id":\#(id),"username":"u\#(id)","is_admin":0}"#.utf8))
        auth.store(serverURL: server, token: "token", refreshToken: refreshToken, user: user)
    }

    /// `meanwhile` happens while the server is answering.
    private func serverHas(_ items: [NotificationItem], meanwhile: (() -> Void)? = nil) {
        let body = try! JSONEncoder().encode(items)
        MockURLProtocol.requestHandler = { request in
            if let meanwhile { DispatchQueue.main.sync(execute: meanwhile) }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
    }

    private func serverAnswers(_ status: @escaping (URLRequest) throws -> Int) {
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: try status(request), httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }
    }

    /// Turned on while the bell has `items`, with the app in the background.
    private func turnOn(_ items: [NotificationItem] = []) async {
        serverHas(items)
        let allowed = await phone.turnOn()
        XCTAssertTrue(allowed)
        phone.scheduleNextCheck()
    }

    func testOffUntilTurnedOnAndThenNothingIsAsked() async {
        XCTAssertFalse(phone.isOn)
        phone.scheduleNextCheck()
        await phone.check()
        XCTAssertFalse(system.isScheduled)
        XCTAssertTrue(MockURLProtocol.capturedRequests.isEmpty)
    }

    func testStartsFromNowThenShowsEachNewOneOnce() async {
        await turnOn([bell(3), bell(2), bell(1)])
        XCTAssertTrue(system.isScheduled)
        XCTAssertEqual(system.texts, [])

        serverHas([bell(4), bell(3), bell(2), bell(1)])
        phone = newProcess()
        await phone.check()
        XCTAssertEqual(system.texts, ["Message 4"])
        XCTAssertEqual(MockURLProtocol.capturedRequests.last?.url?.absoluteString, "https://books.example/api/notifications?limit=20")

        system.removeAll()
        phone = newProcess()
        await phone.check()
        XCTAssertEqual(system.texts, [])
    }

    func testStartsFromNowWithAnEmptyBellToo() async {
        await turnOn()
        serverHas([bell(1)])
        await phone.check()
        XCTAssertEqual(system.texts, ["Message 1"])
    }

    func testReadingThemClearsThem() async {
        await turnOn()
        serverHas([bell(1)])
        await phone.check()
        serverHas([bell(3), bell(2), bell(1)])
        await phone.check()
        XCTAssertEqual(system.texts, ["Message 1", "Message 3\nMessage 2"])

        await phone.read(1)
        XCTAssertEqual(system.texts, ["Message 3\nMessage 2"])
        // One of the two read, for example on the web
        await phone.bellSeen([bell(3, read: true), bell(2), bell(1, read: true)], limit: 50)
        XCTAssertEqual(system.texts, ["Message 3\nMessage 2"])
        serverHas([bell(3, read: true), bell(2, read: true), bell(1, read: true)])
        await phone.check()
        XCTAssertEqual(system.texts, [])
    }

    func testWhatTheOpenBellShowedIsNotShownAgain() async {
        await turnOn()
        await phone.bellSeen([bell(2), bell(1)], limit: 50)
        serverHas([bell(2), bell(1)])
        await phone.check()
        XCTAssertEqual(system.texts, [])
    }

    func testTurningOffStopsAndForgets() async {
        await turnOn()
        serverHas([bell(1)])
        await phone.check()

        phone.turnOff()

        XCTAssertFalse(phone.isOn)
        XCTAssertFalse(system.isScheduled)
        XCTAssertEqual(system.texts, [])
        await turnOn([bell(2), bell(1)])
        XCTAssertEqual(system.texts, [])
    }

    func testAnotherAccountGetsNothingOfItAndHasItOff() async {
        await turnOn()
        serverHas([bell(1)])
        await phone.check()

        signIn(2)
        XCTAssertFalse(phone.isOn, "before anybody told it")
        phone.accountChanged()

        XCTAssertFalse(system.isScheduled)
        XCTAssertEqual(system.texts, [])
        await phone.check()
        XCTAssertEqual(system.texts, [])
        signIn(1)
        phone.accountChanged()
        XCTAssertFalse(phone.isOn)
    }

    func testSignOutForgets() async {
        await turnOn()
        auth.clear()
        phone.accountChanged()
        signIn(1)
        phone.accountChanged()
        XCTAssertFalse(phone.isOn)
        XCTAssertFalse(system.isScheduled)
    }

    func testAnExpiredSignInOnlyPausesIt() async {
        await turnOn()
        serverHas([bell(1)])
        await phone.check()

        auth.clearToken()
        phone.accountChanged()
        XCTAssertEqual(system.texts, [])
        phone.scheduleNextCheck()
        XCTAssertFalse(system.isScheduled)

        signIn(1)
        phone.accountChanged()
        phone.scheduleNextCheck()
        XCTAssertTrue(phone.isOn)
        XCTAssertTrue(system.isScheduled)
    }

    func testSignedOutWhileTheServerWasAnswering() async {
        await turnOn()
        let auth = auth!
        serverHas([bell(1)]) { auth.clear() }
        await phone.check()
        XCTAssertEqual(system.texts, [])

        signIn(1)
        await turnOn()
        serverHas([bell(1)]) { [self] in signIn(2) }
        await phone.check()
        XCTAssertEqual(system.texts, [])
    }

    func testARefusedSignInStopsTheChecksAndSignsNobodyOut() async {
        await turnOn()
        serverAnswers { _ in 401 }

        await phone.check()

        XCTAssertFalse(system.isScheduled)
        XCTAssertTrue(auth.isAuthenticated)
        XCTAssertEqual(auth.refreshToken, "refresh")
        XCTAssertTrue(phone.isOn)
    }

    func testAnUnreachableServerChangesNothing() async {
        await turnOn()
        // Down altogether, failing, and gone just when the token needs renewing
        serverAnswers { _ in throw URLError(.cannotConnectToHost) }
        await phone.check()
        serverAnswers { _ in 503 }
        await phone.check()
        serverAnswers { request in
            if request.url!.path.contains("refresh") { throw URLError(.networkConnectionLost) }
            return 401
        }
        await phone.check()

        XCTAssertTrue(system.isScheduled)
        XCTAssertTrue(auth.isAuthenticated)
        serverHas([bell(1)])
        await phone.check()
        XCTAssertEqual(system.texts, ["Message 1"])
    }

    func testAnExpiredTokenIsRenewed() async {
        await turnOn()
        let items = try! JSONEncoder().encode([bell(1)])
        MockURLProtocol.requestHandler = { request in
            let answer: (Int, Data) = if request.url!.path.contains("refresh") {
                (200, Data(#"{"token":"new","refreshToken":"refresh-2"}"#.utf8))
            } else if request.value(forHTTPHeaderField: "Authorization") == "Bearer new" {
                (200, items)
            } else {
                (401, Data())
            }
            return (HTTPURLResponse(url: request.url!, statusCode: answer.0, httpVersion: nil, headerFields: nil)!, answer.1)
        }
        await phone.check()
        XCTAssertEqual(system.texts, ["Message 1"])
        XCTAssertEqual(auth.refreshToken, "refresh-2")
    }

    func testSignedOutWhileTheTokenWasRenewed() async {
        await turnOn()
        let auth = auth!
        MockURLProtocol.requestHandler = { request in
            guard request.url!.path.contains("refresh") else {
                return (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
            }
            DispatchQueue.main.sync { auth.clear() }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"token":"new","refreshToken":"refresh-2"}"#.utf8))
        }
        await phone.check()
        XCTAssertNil(auth.token)
        XCTAssertNil(auth.refreshToken)
    }

    func testNothingWithoutThePhonesPermission() async {
        system.allowed = false
        let allowed = await phone.turnOn()
        XCTAssertFalse(allowed)
        XCTAssertFalse(phone.isOn)

        // Taken away later
        system.allowed = true
        await turnOn()
        let asked = MockURLProtocol.capturedRequests.count
        system.allowed = false
        await phone.check()
        XCTAssertEqual(MockURLProtocol.capturedRequests.count, asked)
    }

    func testATapKnowsWhereToGo() async {
        await turnOn()
        serverHas([bell(1, type: "new_audiobook", metadata: #"{"audiobook_id":7}"#)])
        await phone.check()
        phone.tapped(system.onScreen[0].userInfo)
        XCTAssertEqual(phone.tap, NotificationTap(itemId: 1, target: .book(id: 7)))

        // Several: the bell
        system.removeAll()
        serverHas([bell(3), bell(2)])
        await phone.check()
        phone.tapped(system.onScreen[0].userInfo)
        XCTAssertEqual(phone.tap, NotificationTap(itemId: nil, target: nil))
        phone.tapHandled()
        XCTAssertNil(phone.tap)
    }
}
