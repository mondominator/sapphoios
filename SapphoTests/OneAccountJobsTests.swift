import XCTest
@testable import Sappho

/// Work that takes several requests belongs to the person it was started for,
/// and ends when they are not signed in any more.
@MainActor
final class OneAccountJobsTests: XCTestCase {
    private var auth: AuthRepository!
    private var api: SapphoAPI!
    private let server = URL(string: "https://books.example")!
    private let store = ProgressStore()
    private var mine = ""

    override func setUp() async throws {
        MockURLProtocol.reset()
        auth = AuthRepository()
        signIn(1)
        mine = auth.accountKey!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        api = SapphoAPI(authRepository: auth, session: URLSession(configuration: configuration))
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        store.clear(account: mine)
        signIn(2)
        store.clear(account: auth.accountKey!)
        auth.clear()
    }

    private func signIn(_ id: Int) {
        let user = try! JSONDecoder().decode(LoginUser.self, from: Data(#"{"id":\#(id),"username":"u\#(id)","is_admin":0}"#.utf8))
        auth.store(serverURL: server, token: "token-\(id)", refreshToken: nil, user: user)
    }

    /// `meanwhile` happens while the server is answering the first request.
    private func serverAnswers(_ body: @escaping (URLRequest) -> String = { _ in "{}" }, meanwhile: @escaping () -> Void = {}) {
        MockURLProtocol.capturedRequests = []
        MockURLProtocol.requestHandler = { request in
            if MockURLProtocol.capturedRequests.count == 1 { DispatchQueue.main.sync(execute: meanwhile) }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body(request).utf8))
        }
    }

    private var tokens: [String] {
        MockURLProtocol.capturedRequests.map { $0.value(forHTTPHeaderField: "Authorization") ?? "nobody" }
    }

    /// What can happen to the sign-in while the work is under way.
    private var changes: [(name: String, change: () -> Void)] {
        [("somebody else", { self.signIn(2) }), ("expired", { self.auth.clearToken() }), ("signed out", { self.auth.clear() })]
    }

    // MARK: Uploads

    private func upload(_ count: Int) async -> (uploaded: Int, error: String?) {
        let files = (1...count).map { number in
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("one-account-\(number).mp3")
            try! Data("audio".utf8).write(to: file)
            return file
        }
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        return await UploadBatch(files: files).upload(to: api) { _ in }
    }

    func testFilesAreUploaded() async {
        serverAnswers { _ in #"{"message":"ok"}"# }
        let result = await upload(2)
        XCTAssertEqual(tokens, ["Bearer token-1", "Bearer token-1"])
        XCTAssertEqual(result.uploaded, 2, result.error ?? "")
    }

    func testTheNextFileIsNotUploadedAsSomebodyElse() async {
        for change in changes {
            signIn(1)
            serverAnswers({ _ in #"{"message":"ok"}"# }, meanwhile: change.change)
            let result = await upload(3)
            XCTAssertEqual(tokens, ["Bearer token-1"], change.name)
            XCTAssertNotNil(result.error, change.name)
        }
    }

    /// The file on its way ends as well.
    func testSigningOutEndsTheUpload() async {
        MockURLProtocol.requestHandler = { request in
            DispatchQueue.main.async { self.auth.clear() }
            Thread.sleep(forTimeInterval: 4)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"message":"ok"}"#.utf8))
        }
        let start = Date()
        let result = await upload(1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertEqual(result.uploaded, 0)
    }

    // MARK: Downloads

    func testADownloadIsForThePersonWhoAskedForIt() async throws {
        serverAnswers()
        let request = try await api.downloadRequest(for: 7)
        XCTAssertEqual(request.url?.absoluteString, "https://books.example/api/audiobooks/7/stream")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-1")

        for change in changes {
            signIn(1)
            serverAnswers(meanwhile: change.change)
            let request = try? await api.downloadRequest(for: 7)
            XCTAssertNil(request, change.name)
        }
    }

    // MARK: Lists that come in pages

    func testTheLibraryOfOnePerson() async {
        let page = (1...SapphoAPI.audiobookPageSize)
            .map { #"{"id":\#($0),"title":"Book \#($0)"}"# }.joined(separator: ",")
        serverAnswers({ _ in #"{"audiobooks":[\#(page)],"total":1500}"# }, meanwhile: { self.signIn(2) })
        let books = try? await api.getAllAudiobooks()
        XCTAssertNil(books)
        XCTAssertEqual(tokens, ["Bearer token-1"])
    }

    // MARK: Positions

    private func waiting(_ account: String) -> [Int: Int] { store.pending(account: account) }

    func testTheRestOfTheQueueStays() async throws {
        let player = AudioPlayerService()
        player.configure(api: api)
        for change in changes {
            signIn(1)
            for id in 7...9 { store.savePending(account: mine, audiobookId: id, position: 1200) }
            serverAnswers(meanwhile: change.change)
            player.syncPendingProgress()
            for _ in 0..<100 where tokens.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(tokens, ["Bearer token-1"], change.name)
            // The one on its way is sent again later when its answer was not awaited.
            XCTAssertGreaterThanOrEqual(waiting(mine).count, 2, change.name)
        }
    }

    /// The book does not play on at the login screen, and its position waits
    /// for the person who listened.
    func testPlaybackEndsWithTheSignIn() async throws {
        for change in changes where change.name != "signed out" {
            signIn(1)
            store.clear(account: mine)
            let player = AudioPlayerService()
            player.configure(api: api)
            serverAnswers()
            player.currentAudiobook = try JSONDecoder().decode(Audiobook.self, from: Data(#"{"id":7,"title":"Tin Harbour"}"#.utf8))
            player.position = 1200
            player.isPlaying = true

            change.change()

            XCTAssertNil(player.currentAudiobook, change.name)
            XCTAssertFalse(player.isPlaying, change.name)
            XCTAssertEqual(waiting(mine), [7: 1200], change.name)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(tokens, [], change.name)
        }
    }

    /// Clearing or finishing a book waits for the requests before it. Another
    /// person's book can have the same number.
    func testAWaitingChangeIsForThePersonWhoAskedForIt() async throws {
        let actions: [(name: String, run: (AudioPlayerService) async throws -> Void)] = [
            ("clear", { try await $0.clearProgress(audiobookId: 8) }),
            ("finished", { try await $0.markFinished(audiobookId: 8) }),
            ("not finished", { _ = try await $0.markNotFinished(audiobookId: 8) })
        ]
        for action in actions {
            for change in changes {
                let name = "\(action.name), \(change.name)"
                signIn(1)
                let player = AudioPlayerService()
                player.configure(api: api)
                store.savePending(account: mine, audiobookId: 7, position: 1200)
                // The next person has the same book in the player.
                serverAnswers({ _ in #"{"id":7,"title":"Tin Harbour","position":5,"completed":0}"# }, meanwhile: {
                    change.change()
                    player.currentAudiobook = Audiobook(id: 8, title: "Salt Road")
                    player.position = 700
                })
                player.syncPendingProgress()
                do {
                    try await action.run(player)
                    XCTFail("\(name): should have thrown")
                } catch {}
                XCTAssertEqual(tokens, ["Bearer token-1"], name)
                XCTAssertEqual(player.position, 700, name)
            }
        }
    }

    func testAFinishWaitsForThePersonWhoListened() async throws {
        for change in changes {
            signIn(1)
            store.clear(account: mine)
            let player = AudioPlayerService()
            player.configure(api: api)
            store.savePending(account: mine, audiobookId: 7, position: 1200)
            serverAnswers({ _ in #"{"id":7,"title":"Tin Harbour"}"# }, meanwhile: change.change)
            player.syncPendingProgress()
            player.currentAudiobook = Audiobook(id: 8, title: "Salt Road", duration: 100)
            player.position = 99.5
            player.handlePlaybackEnd()
            for _ in 0..<100 where tokens.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(tokens, ["Bearer token-1"], change.name)
            XCTAssertNotNil(store.pendingFinish(account: mine, audiobookId: 8), change.name)
        }
    }

    func testARenewedTokenChangesNothing() throws {
        let player = AudioPlayerService()
        player.configure(api: api)
        player.currentAudiobook = try JSONDecoder().decode(Audiobook.self, from: Data(#"{"id":7,"title":"Tin Harbour"}"#.utf8))
        auth.updateTokens(token: "new", refreshToken: "refresh-2")
        signIn(1)
        XCTAssertNotNil(player.currentAudiobook)
    }
}
