import XCTest
@testable import Sappho

/// A request stays with the sign-in it started with: when somebody else signs
/// in while it is under way, neither their server nor their sign-in is touched.
@MainActor
final class SignInSwitchTests: XCTestCase {
    private var auth: AuthRepository!
    private var api: SapphoAPI!
    private let first = URL(string: "https://books.example")!
    private let second = URL(string: "https://other.example")!

    override func setUp() async throws {
        auth = AuthRepository()
        signIn(first, id: 1, token: "old", refreshToken: "refresh-1")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        api = SapphoAPI(authRepository: auth, session: URLSession(configuration: configuration))
        MockURLProtocol.capturedRequests = []
    }

    override func tearDown() async throws {
        MockURLProtocol.requestHandler = nil
        auth.clear()
    }

    private func signIn(_ server: URL, id: Int, token: String, refreshToken: String?) {
        let user = try! JSONDecoder().decode(
            LoginUser.self, from: Data(#"{"id":\#(id),"username":"u\#(id)","is_admin":0}"#.utf8)
        )
        auth.store(serverURL: server, token: token, refreshToken: refreshToken, user: user)
    }

    private func signInElsewhere() {
        signIn(second, id: 2, token: "theirs", refreshToken: "refresh-theirs")
    }

    private func signInSomebodyElseOnTheSameServer() {
        signIn(first, id: 2, token: "theirs", refreshToken: "refresh-theirs")
    }

    /// The first token is refused, every other one is fine.
    private func answers(refresh: Int = 200, onRequest: (() -> Void)? = nil, onRefresh: (() -> Void)? = nil,
                         onReplay: (() -> Void)? = nil, replay: Int = 200) {
        MockURLProtocol.requestHandler = { request in
            let isRefresh = request.url!.path.hasSuffix("auth/refresh")
            let isFirst = request.value(forHTTPHeaderField: "Authorization") == "Bearer old"
            if let meanwhile = isRefresh ? onRefresh : isFirst ? onRequest : onReplay {
                DispatchQueue.main.sync(execute: meanwhile)
            }
            let status = isRefresh ? refresh : isFirst ? 401 : replay
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                    Data((status == 401 ? #"{"error":"No"}"#
                        : isRefresh ? #"{"token":"new","refreshToken":"refresh-2"}"# : "[]").utf8))
        }
    }

    private var asked: [String] {
        MockURLProtocol.capturedRequests.map {
            "\($0.url!.host()!) \($0.url!.path) \($0.value(forHTTPHeaderField: "Authorization") ?? "-")"
        }
    }

    /// The three kinds of request the app makes.
    private var kinds: [(path: String, send: (SapphoAPI) async throws -> Void)] {
        [
            ("/api/notifications", { _ = try await $0.getNotifications() }),
            ("/api/notifications/5/read", { try await $0.markNotificationRead(id: 5) }),
            ("/api/profile/avatar", { try await $0.uploadAvatar(imageData: Data([1])) })
        ]
    }

    private func forEachKind(_ check: (String, (SapphoAPI) async throws -> Void) async -> Void) async {
        for kind in kinds {
            MockURLProtocol.capturedRequests = []
            signIn(first, id: 1, token: "old", refreshToken: "refresh-1")
            await check(kind.path, kind.send)
        }
    }

    private func assertFails(_ send: (SapphoAPI) async throws -> Void, line: UInt = #line) async {
        do {
            try await send(api)
            XCTFail("the request should not succeed", line: line)
        } catch {}
    }

    private func assertTheirSignInIsUntouched(on server: URL, _ path: String, line: UInt = #line) {
        XCTAssertEqual(auth.serverURL, server, path, line: line)
        XCTAssertEqual(auth.token, "theirs", path, line: line)
        XCTAssertEqual(auth.refreshToken, "refresh-theirs", path, line: line)
    }

    func testAnExpiredTokenIsRenewedOnce() async {
        await forEachKind { path, send in
            answers()
            try? await send(api)
            XCTAssertEqual(asked, [
                "books.example \(path) Bearer old", "books.example /api/auth/refresh -", "books.example \(path) Bearer new"
            ])
            XCTAssertEqual(auth.refreshToken, "refresh-2", path)
        }
    }

    func testSwitchedDuringTheRequest() async {
        await forEachKind { path, send in
            answers(onRequest: { [self] in signInElsewhere() })
            await assertFails(send)
            XCTAssertEqual(asked, ["books.example \(path) Bearer old"])
            assertTheirSignInIsUntouched(on: second, path)
        }
    }

    func testSomebodyElseOnTheSameServerDuringTheRequest() async {
        await forEachKind { path, send in
            answers(onRequest: { [self] in signInSomebodyElseOnTheSameServer() })
            await assertFails(send)
            XCTAssertEqual(asked, ["books.example \(path) Bearer old"])
            assertTheirSignInIsUntouched(on: first, path)
        }
    }

    func testSwitchedDuringTheRefresh() async {
        await forEachKind { path, send in
            answers(onRefresh: { [self] in signInElsewhere() })
            await assertFails(send)
            XCTAssertEqual(asked, ["books.example \(path) Bearer old", "books.example /api/auth/refresh -"])
            assertTheirSignInIsUntouched(on: second, path)
        }
    }

    func testSwitchedDuringARefusedRefresh() async {
        await forEachKind { path, send in
            answers(refresh: 401, onRefresh: { [self] in signInElsewhere() })
            await assertFails(send)
            assertTheirSignInIsUntouched(on: second, path)
        }
    }

    func testSwitchedDuringARefusedReplay() async {
        await forEachKind { path, send in
            answers(onReplay: { [self] in signInElsewhere() }, replay: 401)
            await assertFails(send)
            assertTheirSignInIsUntouched(on: second, path)
        }
    }

    func testARefusedRefreshSignsOut() async {
        await forEachKind { path, send in
            answers(refresh: 401)
            await assertFails(send)
            XCTAssertNil(auth.token, path)
        }
    }

    /// The token is seconds old, so it is not the token: see AuthFailurePolicy.
    func testARefusedReplayKeepsTheSignIn() async {
        await forEachKind { path, send in
            answers(replay: 401)
            await assertFails(send)
            XCTAssertEqual(auth.token, "new", path)
        }
    }
}
