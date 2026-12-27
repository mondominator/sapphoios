import XCTest
@testable import Sappho

/// An expired token that could not be renewed: only the server's own refusal
/// of the refresh signs out. Anything else fails the request, and the next one
/// tries again.
@MainActor
final class KeepSignInTests: XCTestCase {
    private var auth: AuthRepository!
    private var api: SapphoAPI!
    private let server = URL(string: "https://books.example")!
    private let refusal = Data(#"{"error":"Invalid or expired refresh token"}"#.utf8)
    private let page = Data("<!DOCTYPE html><html><body>Sign in to the network</body></html>".utf8)

    override func setUp() async throws {
        auth = AuthRepository()
        signIn(refreshToken: "refresh-1")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        api = SapphoAPI(authRepository: auth, session: URLSession(configuration: configuration))
        MockURLProtocol.capturedRequests = []
    }

    override func tearDown() async throws {
        MockURLProtocol.requestHandler = nil
        auth.clear()
    }

    private func signIn(refreshToken: String?) {
        let user = try! JSONDecoder().decode(LoginUser.self, from: Data(#"{"id":1,"username":"u1","is_admin":0}"#.utf8))
        auth.store(serverURL: server, token: "old", refreshToken: refreshToken, user: user)
    }

    private struct Answer {
        var status = 200
        var body = Data(#"{"token":"new","refreshToken":"refresh-2"}"#.utf8)
        var from: String?
        var error: URLError.Code?
    }

    /// The token "old" has expired; the refresh is answered with `refresh`.
    private func answers(refresh: Answer, expired: Answer = Answer(status: 401, body: Data("{}".utf8)), onExpired: (() -> Void)? = nil) {
        MockURLProtocol.requestHandler = { request in
            let isRefresh = request.url!.path.hasSuffix("auth/refresh")
            let isExpired = request.value(forHTTPHeaderField: "Authorization") == "Bearer old"
            if !isRefresh, isExpired, let onExpired { DispatchQueue.main.sync(execute: onExpired) }
            let answer = isRefresh ? refresh : isExpired ? expired : Answer(body: Data("[]".utf8))
            if let error = answer.error { throw URLError(error) }
            let url = answer.from.flatMap { URL(string: $0) } ?? request.url!
            return (HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: nil)!, answer.body)
        }
    }

    private var refreshes: Int {
        MockURLProtocol.capturedRequests.filter { $0.url!.path.hasSuffix("auth/refresh") }.count
    }

    /// The kinds of request the app makes, the background check included.
    private var kinds: [(name: String, send: (SapphoAPI) async throws -> Void)] {
        let account = auth.accountKey!
        return [
            ("request", { _ = try await $0.getNotifications() }),
            ("void request", { try await $0.markNotificationRead(id: 5) }),
            ("upload", { try await $0.uploadAvatar(imageData: Data([1])) }),
            ("background check", { _ = try await $0.checkNotifications(limit: 20, account: account) })
        ]
    }

    private func failure(of send: (SapphoAPI) async throws -> Void) async -> Error? {
        do {
            try await send(api)
            return nil
        } catch {
            return error
        }
    }

    private func assertIsSignedIn(_ message: String, line: UInt = #line) {
        XCTAssertEqual(auth.token, "old", message, line: line)
        XCTAssertEqual(auth.refreshToken, "refresh-1", message, line: line)
        XCTAssertEqual(auth.serverURL, server, message, line: line)
    }

    func testARefreshThatFailedKeepsTheSignIn() async {
        let failures: [(String, Answer)] = [
            ("no connection", Answer(error: .notConnectedToInternet)),
            ("connection lost", Answer(error: .networkConnectionLost)),
            ("server not found", Answer(error: .cannotFindHost)),
            ("timeout", Answer(error: .timedOut)),
            ("500", Answer(status: 500, body: Data(#"{"error":"Refresh failed"}"#.utf8))),
            ("502 page", Answer(status: 502, body: page)),
            ("503", Answer(status: 503, body: Data())),
            ("429", Answer(status: 429, body: Data(#"{"error":"Too many attempts"}"#.utf8))),
            ("404", Answer(status: 404, body: refusal)),
            ("page with 200", Answer(body: page)),
            ("page with 401", Answer(status: 401, body: page)),
            ("page with 403", Answer(status: 403, body: page)),
            ("nothing with 401", Answer(status: 401, body: Data())),
            ("refused somewhere else", Answer(status: 401, body: refusal, from: "https://portal.example/api/auth/refresh")),
            ("refused on another page", Answer(status: 403, body: refusal, from: "https://books.example/sign-in")),
            ("nothing", Answer(body: Data())),
            ("no tokens", Answer(body: Data("{}".utf8))),
            ("empty tokens", Answer(body: Data(#"{"token":"","refreshToken":""}"#.utf8)))
        ]
        for (name, answer) in failures {
            for kind in kinds {
                let what = "\(kind.name), \(name)"
                signIn(refreshToken: "refresh-1")
                answers(refresh: answer)
                let error = await failure(of: kind.send)
                XCTAssertNotNil(error, what)
                if case APIError.httpError(statusCode: 401, _, _) = error! { XCTFail("\(what): is no refusal") }
                if answer.error != nil {
                    guard case APIError.networkError = error! else { XCTFail("\(what): \(error!)"); continue }
                }
                assertIsSignedIn(what)

                answers(refresh: Answer())
                let next = await failure(of: kind.send)
                XCTAssertNil(next, "\(what): the next one goes through")
                XCTAssertEqual(auth.refreshToken, "refresh-2", what)
            }
        }
    }

    func testTheServersRefusalSignsOut() async {
        for status in [401, 403] {
            for kind in kinds where kind.name != "background check" {
                signIn(refreshToken: "refresh-1")
                answers(refresh: Answer(status: status, body: refusal))
                let error = await failure(of: kind.send)
                guard case APIError.httpError(statusCode: 401, _, _)? = error else {
                    XCTFail("\(kind.name): \(String(describing: error))")
                    continue
                }
                XCTAssertNil(auth.token, "\(kind.name), \(status)")
                XCTAssertNil(auth.refreshToken, "\(kind.name), \(status)")
            }
        }
    }

    // MARK: iOS ends the time of a background check

    /// The new token is kept: the server does not take the old one again.
    func testARefreshIsFinishedInTheBackground() async {
        var log: [String] = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        api = SapphoAPI(authRepository: auth, session: URLSession(configuration: configuration), keepAwake: { [auth] in
            log.append("awake with \(auth!.refreshToken!)")
            return { log.append("done with \(auth!.refreshToken!)") }
        })
        answers(refresh: Answer())
        let account = auth.accountKey!, api = api!
        let check = Task { try await api.checkNotifications(limit: 20, account: account) }
        let answer = MockURLProtocol.requestHandler!
        MockURLProtocol.requestHandler = { request in
            if request.url!.path.hasSuffix("auth/refresh") { check.cancel() }
            return try answer(request)
        }
        _ = try? await check.value
        XCTAssertEqual(auth.refreshToken, "refresh-2")
        XCTAssertEqual(log, ["awake with refresh-1", "done with refresh-2"])

        // Also when it fails
        signIn(refreshToken: "refresh-1")
        log = []
        answers(refresh: Answer(error: .timedOut))
        _ = try? await api.getNotifications()
        XCTAssertEqual(log, ["awake with refresh-1", "done with refresh-1"])
        let refresh = MockURLProtocol.capturedRequests.last { $0.url!.path.hasSuffix("auth/refresh") }
        XCTAssertLessThanOrEqual(refresh!.timeoutInterval, 20)
    }

    // MARK: Without a refresh token, from before there were any

    func testWithoutARefreshTokenOnlyTheServersRefusalSignsOut() async {
        for kind in kinds where kind.name != "background check" {
            signIn(refreshToken: nil)
            answers(refresh: Answer(), expired: Answer(status: 401, body: page))
            _ = await failure(of: kind.send)
            XCTAssertEqual(auth.token, "old", kind.name)

            answers(refresh: Answer(), expired: Answer(status: 401, body: Data(#"{"error":"Invalid or expired token"}"#.utf8)))
            _ = await failure(of: kind.send)
            XCTAssertNil(auth.token, kind.name)
        }
        XCTAssertEqual(refreshes, 0)
    }

    // MARK: Several requests at once

    /// How many of ten requests at once went through.
    private func tenAtOnce() async -> Int {
        let api = api!
        return await withTaskGroup(of: Bool.self) { group in
            for id in 1...10 {
                group.addTask { (try? await api.markNotificationRead(id: id)) != nil }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
    }

    func testSeveralAtOnceShareOneRefresh() async {
        answers(refresh: Answer())
        let through = await tenAtOnce()
        XCTAssertEqual(through, 10)
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(auth.refreshToken, "refresh-2")
    }

    func testSeveralAtOnceKeepTheSignInWhenTheRefreshFails() async {
        answers(refresh: Answer(error: .notConnectedToInternet))
        let through = await tenAtOnce()
        XCTAssertEqual(through, 0)
        assertIsSignedIn("ten at once")
    }

    /// Refused after another request has renewed the token: it uses that one.
    func testRefusedAfterTheTokenWasRenewed() async {
        for kind in kinds {
            signIn(refreshToken: "refresh-1")
            answers(refresh: Answer(status: 401, body: refusal), onExpired: { [auth] in
                auth!.updateTokens(token: "new", refreshToken: "refresh-2")
            })
            let error = await failure(of: kind.send)
            XCTAssertNil(error, kind.name)
            XCTAssertEqual(auth.token, "new", kind.name)
        }
        XCTAssertEqual(refreshes, 0)
    }
}
