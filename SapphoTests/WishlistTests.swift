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
        config.protocolClasses = [MockURLProtocol.self]
        api = SapphoAPI(authRepository: authRepo, session: URLSession(configuration: config))
        store = WishlistStore()
        changes = []
        answers = ["GET /api/wishlist": (200, wishlist())]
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
        XCTAssertTrue(store.hasLoaded, "a 404 is an answer, not a failure")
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
}
