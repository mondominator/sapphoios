import XCTest
@testable import Sappho

/// The server's one wishlist: hidden when there is none to see, and only what
/// was changed is sent.
@MainActor
final class WishlistTests: XCTestCase {
    private var authRepo: AuthRepository!
    private var api: SapphoAPI!
    private var store: WishlistStore!
    /// Requests as "METHOD path body", except the loads.
    private var changes: [String] = []
    private var answers: [String: (Int, String)] = [:]

    private let lines = """
    [{"id": 1, "text": "Tin Harbour", "added_by": "Ann", "can_edit": true, "created_at": "2026-12-25"},
     {"id": 2, "text": "Anything by Bo Marsh", "added_by": "Bob", "can_edit": false},
     {"id": 3, "text": "Salt and Lantern", "added_by": null, "can_edit": false}]
    """

    private func wishlist(name: String = "Wishlist", isPublic: Bool = true, canManage: Bool = true) -> String {
        """
        {"wishlist": {"name": "\(name)", "is_public": \(isPublic), "can_manage": \(canManage), "items": \(lines)},
         "can_create": false}
        """
    }

    override func setUp() async throws {
        MockURLProtocol.reset()
        authRepo = AuthRepository()
        authRepo.clear()
        authRepo.store(
            serverURL: URL(string: "https://sappho.test.com")!,
            token: "test-token",
            refreshToken: nil,
            user: try JSONDecoder().decode(
                LoginUser.self,
                from: Data(#"{"id": 1, "username": "test", "is_admin": 0}"#.utf8)
            )
        )
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SlowAnswers.self]
        SlowAnswers.reset()
        api = SapphoAPI(authRepository: authRepo, session: URLSession(configuration: config))
        store = WishlistStore()
        changes = []
        // The app does not know the display name until it asks for the profile.
        answers = [
            "GET /api/wishlist": (200, wishlist()),
            "GET /api/profile": (200, #"{"id": 1, "username": "test", "display_name": " Ann Lee ", "is_admin": 1}"#)
        ]
        MockURLProtocol.requestHandler = { [unowned self] request in
            let key = "\(request.httpMethod!) \(request.url!.path)"
            if request.httpMethod != "GET" {
                changes.append("\(key) \(Self.body(of: request))".trimmingCharacters(in: .whitespaces))
            }
            let (status, json) = answers[key] ?? (200, #"{"success": true}"#)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (response, Data(json.utf8))
        }
    }

    override func tearDown() async throws {
        authRepo.clear()
        SlowAnswers.reset()
        MockURLProtocol.reset()
    }

    private static func body(of request: URLRequest) -> String {
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let sorted = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        else { return "" }
        return String(bytes: sorted, encoding: .utf8) ?? ""
    }

    private func load() async { await store.load(from: api) }
    private var texts: [String] { store.list?.items.map(\.text) ?? [] }

    // MARK: - What is shown

    func testShowsTheListWithNamesAndRights() async {
        await load()
        XCTAssertEqual(store.list?.name, "Wishlist")
        XCTAssertEqual(store.list?.canManage, true)
        XCTAssertEqual(store.list?.items.map(\.addedBy), ["Ann", "Bob", nil])
        XCTAssertEqual(store.list?.items.map(\.canEdit), [true, false, false])
        XCTAssertFalse(store.canCreate)
    }

    func testAnOlderServerHasNothingToShowOrMake() async {
        answers["GET /api/wishlist"] = (404, #"{"error": "Not found"}"#)
        await load()
        XCTAssertNil(store.list)
        XCTAssertFalse(store.canCreate)
        XCTAssertNil(store.error)
    }

    func testAPrivateListIsHiddenAndAnAdminWithoutOneMayMakeIt() async {
        answers["GET /api/wishlist"] = (200, #"{"wishlist": null, "can_create": false}"#)
        await load()
        XCTAssertNil(store.list)
        XCTAssertFalse(store.canCreate)

        answers["GET /api/wishlist"] = (200, #"{"wishlist": null, "can_create": true}"#)
        await load()
        XCTAssertNil(store.list)
        XCTAssertTrue(store.canCreate)
    }

    func testAFailedReloadKeepsWhatIsOnScreen() async {
        await load()
        answers["GET /api/wishlist"] = (500, "{}")
        await load()
        XCTAssertEqual(texts.count, 3)
    }

    // MARK: - Changes

    func testCreate() async {
        answers["GET /api/wishlist"] = (200, #"{"wishlist": null, "can_create": true}"#)
        answers["POST /api/wishlist"] = (201, wishlist())
        await load()
        let created = await store.create(name: " Wishlist ", isPublic: true)
        XCTAssertTrue(created)
        XCTAssertEqual(changes, [#"POST /api/wishlist {"is_public":true,"name":"Wishlist"}"#])
        XCTAssertNotNil(store.list)
        XCTAssertFalse(store.canCreate)
    }

    func testSettingsSendOnlyWhatChanged() async {
        await load()
        let opened = store.list!
        // Another admin made it private since; a rename must not make it public again.
        answers["PUT /api/wishlist"] = (200, wishlist(name: "Wishes", isPublic: false))
        _ = await store.saveSettings(name: "Wishes ", isPublic: true, opened: opened)
        XCTAssertEqual(store.list?.isPublic, false)
        _ = await store.saveSettings(name: "Wishlist", isPublic: false, opened: opened)
        let unchanged = await store.saveSettings(name: "Wishlist", isPublic: true, opened: opened)
        XCTAssertTrue(unchanged)
        XCTAssertEqual(changes, [
            #"PUT /api/wishlist {"name":"Wishes"}"#,
            #"PUT /api/wishlist {"is_public":false}"#
        ])
    }

    func testAddEditAndRemove() async {
        await load()
        answers["POST /api/wishlist/items"] = (201, #"{"id": 4, "text": "New", "can_edit": true}"#)
        answers["PUT /api/wishlist/items/1"] = (200, #"{"id": 1, "text": "Tin Harbor", "can_edit": true}"#)
        let first = store.list!.items[0]
        _ = await store.add("  New ")
        _ = await store.edit(first, text: " Tin Harbor ")
        _ = await store.edit(first, text: first.text)
        XCTAssertEqual(texts, ["Tin Harbor", "Anything by Bo Marsh", "Salt and Lantern", "New"])
        _ = await store.remove(first)
        XCTAssertEqual(texts, ["Anything by Bo Marsh", "Salt and Lantern", "New"])
        XCTAssertEqual(changes, [
            #"POST /api/wishlist/items {"text":"New"}"#,
            #"PUT /api/wishlist/items/1 {"text":"Tin Harbor"}"#,
            "DELETE /api/wishlist/items/1"
        ])
    }

    func testReorder() async {
        await load()
        let moved = await store.move(from: IndexSet(integer: 2), to: 0)
        XCTAssertTrue(moved)
        XCTAssertEqual(store.list?.items.map(\.id), [3, 1, 2])
        XCTAssertEqual(changes, [#"PUT /api/wishlist/order {"order":[3,1,2]}"#])
    }

    func testDelete() async {
        await load()
        let deleted = await store.delete()
        XCTAssertTrue(deleted)
        XCTAssertNil(store.list)
        XCTAssertEqual(changes, ["DELETE /api/wishlist"])
    }

    func testAFailedChangeSaysWhyAndShowsWhatTheServerHas() async {
        await load()
        answers["PUT /api/wishlist/order"] = (500, #"{"error": "Internal server error"}"#)
        let moved = await store.move(from: IndexSet(integer: 2), to: 0)
        XCTAssertFalse(moved)
        XCTAssertEqual(store.error, "Internal server error")
        XCTAssertEqual(store.list?.items.map(\.id), [1, 2, 3])

        // Made private meanwhile: the list disappears for this person.
        answers["POST /api/wishlist/items"] = (404, #"{"error": "Wishlist not found"}"#)
        answers["GET /api/wishlist"] = (200, #"{"wishlist": null, "can_create": false}"#)
        let added = await store.add("New")
        XCTAssertFalse(added)
        XCTAssertEqual(store.error, "Wishlist not found")
        XCTAssertNil(store.list)
    }

    // MARK: - Slow and lost answers

    /// The list with one more line at its end.
    private func wishlist(with id: Int, _ text: String, by name: String, canManage: Bool = false) -> String {
        wishlist(canManage: canManage).replacingOccurrences(
            of: #""can_edit": false}]"#,
            with: #""can_edit": false}, {"id": \#(id), "text": "\#(text)", "added_by": "\#(name)", "can_edit": true}]"#
        )
    }
    private var adds: Int { changes.filter { $0.hasPrefix("POST /api/wishlist/items") }.count }

    func testALineWhoseAnswerWasLostIsNotAddedAgain() async {
        answers["GET /api/wishlist"] = (200, wishlist(canManage: false))
        await load()
        answers["POST /api/wishlist/items"] = (504, "{}")
        answers["GET /api/wishlist"] = (200, wishlist(with: 4, "Red Kite", by: "test"))
        store.newText = "Red  Kite "
        let added = await store.addNewText()
        XCTAssertTrue(added)
        XCTAssertNil(store.error)
        XCTAssertEqual(store.newText, "")
        XCTAssertEqual(texts.last, "Red Kite")
        XCTAssertEqual(adds, 1)
    }

    func testWhileTheListCannotBeLoadedTheNextAddLooksFirst() async {
        await load()
        answers["POST /api/wishlist/items"] = (504, "{}")
        answers["GET /api/wishlist"] = (504, "{}")
        let lost = await store.add("Red Kite")
        XCTAssertFalse(lost)
        XCTAssertNotNil(store.error)
        // Still unknown: nothing is sent.
        let unknown = await store.add("Red Kite")
        XCTAssertFalse(unknown)
        XCTAssertNotNil(store.error)
        XCTAssertEqual(adds, 1)

        answers["GET /api/wishlist"] = (200, wishlist(with: 4, "Red Kite", by: "Ann Lee", canManage: true))
        let found = await store.add("Red Kite")
        XCTAssertTrue(found)
        XCTAssertNil(store.error)
        XCTAssertEqual(adds, 1)

        // Wanted a second time, now that the first one is known.
        answers["POST /api/wishlist/items"] = (201, #"{"id": 5, "text": "Red Kite", "can_edit": true}"#)
        let again = await store.add("Red Kite")
        XCTAssertTrue(again)
        XCTAssertEqual(adds, 2)
    }

    func testOnlyANewLineOfThisPersonCountsAsSaved() async {
        await load()
        answers["POST /api/wishlist/items"] = (504, "{}")
        // An old line with the same text, then a new one by somebody else.
        let old = await store.add("Tin Harbour")
        XCTAssertFalse(old)
        answers["GET /api/wishlist"] = (200, wishlist(with: 4, "Red Kite", by: "Bob", canManage: true))
        let others = await store.add("Red Kite")
        XCTAssertFalse(others)
        answers["POST /api/wishlist/items"] = (201, #"{"id": 5, "text": "Red Kite", "can_edit": true}"#)
        let sent = await store.add("Red Kite")
        XCTAssertTrue(sent)
        XCTAssertEqual(adds, 3)
    }

    func testAnAdminsOwnLineIsKnownByTheNameTheServerShows() async {
        await load()
        answers["POST /api/wishlist/items"] = (504, "{}")
        answers["GET /api/wishlist"] = (200, wishlist(with: 4, "Red Kite", by: "Ann Lee", canManage: true))
        let profile = answers["GET /api/profile"]!
        answers["GET /api/profile"] = (504, "{}")
        let unknown = await store.add("Red Kite")
        XCTAssertFalse(unknown)
        // Whose line it is cannot be told yet: nothing is sent.
        let stillUnknown = await store.add("Red Kite")
        XCTAssertFalse(stillUnknown)
        XCTAssertEqual(adds, 1)

        answers["GET /api/profile"] = profile
        let found = await store.add("Red Kite")
        XCTAssertTrue(found)
        XCTAssertNil(store.error)
        XCTAssertEqual(adds, 1)

        // Without a display name, the server shows the username.
        answers["GET /api/profile"] = (200, #"{"id": 1, "username": "test", "display_name": null, "is_admin": 1}"#)
        answers["GET /api/wishlist"] = (200, wishlist(with: 5, "Salt Road", by: "test", canManage: true))
        let byUsername = await store.add("Salt Road")
        XCTAssertTrue(byUsername)
        XCTAssertEqual(adds, 2)
    }

    func testTextTypedDuringASlowAddStays() async {
        await load()
        store.newText = "First"
        answers["POST /api/wishlist/items"] = (201, #"{"id": 4, "text": "First", "can_edit": true}"#)
        let adding = Task { await store.addNewText() }
        await SlowAnswers.hold("POST /api/wishlist/items")
        store.newText = "Second"
        SlowAnswers.release()
        let added = await adding.value
        XCTAssertTrue(added)
        XCTAssertEqual(store.newText, "Second")
    }

    func testAReloadDuringASlowAddShowsTheLineOnce() async {
        await load()
        answers["POST /api/wishlist/items"] = (201, #"{"id": 4, "text": "New", "can_edit": true}"#)
        let adding = Task { await store.add("New") }
        await SlowAnswers.hold("POST /api/wishlist/items")
        answers["GET /api/wishlist"] = (200, wishlist(with: 4, "New", by: "test", canManage: true))
        await load()
        SlowAnswers.release()
        _ = await adding.value
        XCTAssertEqual(store.list?.items.map(\.id), [1, 2, 3, 4])
    }

    func testAReloadOlderThanAnAddDoesNotHideTheLine() async {
        await load()
        answers["POST /api/wishlist/items"] = (201, #"{"id": 4, "text": "New", "can_edit": true}"#)
        let reloading = Task { await load() }
        await SlowAnswers.hold("GET /api/wishlist")
        answers["GET /api/wishlist"] = (200, wishlist(with: 4, "New", by: "test", canManage: true))
        _ = await store.add("New")
        SlowAnswers.release()
        await reloading.value
        XCTAssertEqual(store.list?.items.map(\.id), [1, 2, 3, 4])
    }

    func testOfflineSaysWhyThereIsNothing() async {
        let list = answers["GET /api/wishlist"]!
        answers["GET /api/wishlist"] = (503, #"{"error": "The server is starting"}"#)
        await load()
        XCTAssertNil(store.list)
        XCTAssertEqual(store.loadError, "The server is starting")
        answers["GET /api/wishlist"] = list
        await load()
        XCTAssertNil(store.loadError)
        XCTAssertNotNil(store.list)
    }
}

/// Answers like `MockURLProtocol`. A test can hold one answer back, made when the
/// request came in, and do something else meanwhile.
private final class SlowAnswers: URLProtocol {
    private static let lock = NSLock()
    private static var held: String?
    private static var answer: (() -> Void)?

    static func reset() {
        lock.withLock {
            held = nil
            answer = nil
        }
    }

    /// Call right after starting the request, before anything else can run.
    @MainActor
    static func hold(_ key: String) async {
        lock.withLock { held = key }
        while lock.withLock({ answer == nil }) { try? await Task.sleep(for: .milliseconds(5)) }
    }

    static func release() {
        let deliver = lock.withLock {
            defer { answer = nil }
            return answer
        }
        deliver?()
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let (response, data) = try? MockURLProtocol.requestHandler?(request) else { return }
        let deliver = { [self] in
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        let isHeld = Self.lock.withLock {
            guard Self.held == "\(request.httpMethod!) \(request.url!.path)" else { return false }
            Self.held = nil
            Self.answer = deliver
            return true
        }
        if !isHeld { deliver() }
    }
}
