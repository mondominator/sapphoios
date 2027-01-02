import MediaPlayer
import XCTest
@testable import Sappho

/// Signing in and out, and what stays on the phone for whom.
@MainActor
final class SignInAndDownloadsTests: XCTestCase {
    private var auth: AuthRepository!
    private var api: SapphoAPI!
    private var root: URL!
    private let server = URL(string: "https://books.example")!
    private let store = ProgressStore()

    override func setUp() async throws {
        MockURLProtocol.reset()
        auth = AuthRepository()
        auth.clear()
        KeychainService().delete(EndedSessionStore.key)
        api = SapphoAPI(authRepository: auth, session: URLSession(configuration: Self.mocked))
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        serverAnswers()
    }

    override func tearDown() async throws {
        for id in 1...2 {
            signIn(id)
            store.clear(account: auth.accountKey!)
        }
        auth.clear()
        KeychainService().delete(EndedSessionStore.key)
        MockURLProtocol.reset()
        try? FileManager.default.removeItem(at: root)
    }

    private static var mocked: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return configuration
    }

    private func signIn(_ id: Int) {
        let user = try! JSONDecoder().decode(LoginUser.self, from: Data(#"{"id":\#(id),"username":"u\#(id)","is_admin":0}"#.utf8))
        auth.store(serverURL: server, token: "token-\(id)", refreshToken: "refresh-\(id)", user: user)
    }

    private func serverAnswers(_ status: Int = 200, _ body: Data = Data("{}".utf8), meanwhile: ((URLRequest) -> Void)? = nil) {
        MockURLProtocol.requestHandler = { request in
            meanwhile?(request)
            guard let url = request.url else { throw URLError(.unsupportedURL) }
            return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, body)
        }
    }

    private func asked(_ path: String) -> URLRequest? {
        MockURLProtocol.capturedRequests.first { $0.url?.path == path }
    }

    private func body(_ request: URLRequest?) throws -> [String: String] {
        let stream = try XCTUnwrap(request?.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = stream.read(&buffer, maxLength: buffer.count)
        return try JSONDecoder().decode([String: String].self, from: Data(buffer.prefix(max(count, 0))))
    }

    private func wait(_ what: String, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !done() {
            guard Date() < deadline else { return XCTFail("not in time: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - Two-step sign-in

    func testTwoStepSignInAsksForACode() async throws {
        serverAnswers(200, Data(#"{"mfa_required":true,"mfa_token":"half","message":"MFA verification required"}"#.utf8))
        do {
            _ = try await api.login(serverURL: server, username: "u", password: "p")
            XCTFail("signed in without the code")
        } catch let next as LoginCodeRequired {
            XCTAssertEqual(next.mfaToken, "half")
        }

        serverAnswers(200, Data(#"{"token":"t","refreshToken":"r","user":{"id":1,"username":"u","is_admin":0}}"#.utf8))
        let answer = try await api.verifyLoginCode(serverURL: server, mfaToken: "half", code: "123 456")
        XCTAssertEqual(answer.token, "t")
        XCTAssertEqual(answer.refreshToken, "r")
        XCTAssertEqual(try body(asked("/api/auth/verify-mfa")), ["mfa_token": "half", "token": "123456"])
    }

    // MARK: - Signing out

    private var logouts: [URLRequest] {
        MockURLProtocol.capturedRequests.filter { $0.url?.path == "/api/auth/logout" }
    }

    private func bearer(_ request: URLRequest) -> String? { request.value(forHTTPHeaderField: "Authorization") }

    func testSigningOutIsToldToTheServer() async throws {
        signIn(1)
        api.signOut()
        XCTAssertFalse(api.isSignedIn, "at once")
        try await wait("the request") { !logouts.isEmpty }
        XCTAssertEqual(logouts.map(bearer), ["Bearer token-1"])
        XCTAssertEqual(try body(logouts.first), ["refreshToken": "refresh-1"])
    }

    /// `token-1` has expired; a refresh answers after `meanwhile`.
    private func tokenHasExpired(meanwhile: (() -> Void)? = nil) {
        MockURLProtocol.requestHandler = { request in
            let isRefresh = request.url!.path == "/api/auth/refresh"
            if isRefresh, let meanwhile { DispatchQueue.main.sync(execute: meanwhile) }
            let isOld = request.value(forHTTPHeaderField: "Authorization") == "Bearer token-1"
            return (HTTPURLResponse(url: request.url!, statusCode: isOld ? 401 : 200, httpVersion: nil, headerFields: nil)!,
                    Data((isRefresh ? #"{"token":"token-1b","refreshToken":"refresh-1b"}"# : #"{"error":"No"}"#).utf8))
        }
    }

    func testSigningOutWithAnExpiredToken() async throws {
        signIn(1)
        tokenHasExpired()
        api.signOut()
        try await wait("the second request") { logouts.count == 2 }
        XCTAssertEqual(logouts.map(bearer), ["Bearer token-1", "Bearer token-1b"])
        XCTAssertEqual(try body(logouts.last), ["refreshToken": "refresh-1b"])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(logouts.count, 2)
        XCTAssertNil(auth.token)
        XCTAssertNil(auth.refreshToken)
    }

    func testSigningOutWhileTheTokenIsRenewed() async throws {
        signIn(1)
        tokenHasExpired(meanwhile: { self.api.signOut() })
        _ = try? await api.getNotifications()
        try await wait("the request") { !logouts.isEmpty }
        XCTAssertEqual(logouts.map(bearer), ["Bearer token-1b"])
        XCTAssertEqual(try body(logouts.first), ["refreshToken": "refresh-1b"])
        XCTAssertEqual(MockURLProtocol.capturedRequests.filter { $0.url?.path == "/api/auth/refresh" }.count, 1)
        XCTAssertNil(auth.token)
        XCTAssertNil(auth.refreshToken)
    }

    private let signedOut = Data(#"{"message":"Logged out successfully"}"#.utf8)

    func testOnlyTheServersAnswerEndsASession() async throws {
        let page = Data("<html><body>Welcome to the hotel</body></html>".utf8)
        let refused = Data(#"{"error":"No"}"#.utf8)
        for (status, body, isOver) in [
            (200, page, false), (403, page, false), (401, page, false), (500, refused, false),
            (200, signedOut, true), (401, refused, true)
        ] {
            let name = "\(status) \(String(decoding: body, as: UTF8.self))"
            EndedSessionStore().save(EndedSession(serverURL: server, token: "a", refreshToken: "b"))
            MockURLProtocol.capturedRequests = []
            serverAnswers(status, body)
            _ = launchPlayer()
            try await wait(name) { !logouts.isEmpty }
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(EndedSessionStore().all().isEmpty, isOver, name)
            KeychainService().delete(EndedSessionStore.key)
        }
    }

    private func launchPlayer() -> AudioPlayerService {
        api = SapphoAPI(authRepository: auth, session: URLSession(configuration: Self.mocked))
        let player = AudioPlayerService()
        player.configure(api: api)
        return player
    }

    func testSigningOutOfflineIsToldToTheServerLater() async throws {
        signIn(1)
        MockURLProtocol.requestHandler = { _ in throw URLError(.notConnectedToInternet) }
        let player = launchPlayer()
        api.signOut()
        try await wait("the first try") { logouts.count == 1 }
        try await Task.sleep(for: .milliseconds(200))

        NetworkMonitor.shared.onReturn?()
        try await wait("the second try") { logouts.count == 2 }
        try await Task.sleep(for: .milliseconds(200))

        serverAnswers(200, signedOut)
        let next = launchPlayer()
        try await wait("the third try") { logouts.count == 3 }
        XCTAssertEqual(logouts.map(bearer), Array(repeating: "Bearer token-1", count: 3))
        XCTAssertEqual(try body(logouts.last), ["refreshToken": "refresh-1"])

        // The server knows now.
        try await Task.sleep(for: .milliseconds(200))
        NetworkMonitor.shared.onReturn?()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(logouts.count, 3)
        withExtendedLifetime((player, next)) {}
    }

    func testAnEndedSessionIsForgottenWhenItIsOver() async throws {
        EndedSessionStore().save(EndedSession(serverURL: server, token: "a", refreshToken: "b", endedAt: Date().addingTimeInterval(-91 * 24 * 3600)))
        MockURLProtocol.requestHandler = { request in // the server refuses it
            (HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data(#"{"error":"No"}"#.utf8))
        }
        _ = launchPlayer()
        try await wait("the list") { EndedSessionStore().all().isEmpty }
        XCTAssertEqual(logouts.count, 0)

        EndedSessionStore().save(EndedSession(serverURL: server, token: "a", refreshToken: "b"))
        _ = launchPlayer()
        try await wait("the list") { EndedSessionStore().all().isEmpty }
        XCTAssertEqual(logouts.count, 1)
    }

    // MARK: - Covers

    private func saveCover() { ImageCache.shared.setImage(UIImage(systemName: "book")!, for: "cover") }
    private var hasCover: Bool { ImageCache.shared.image(for: "cover") != nil }

    func testCoversStayWithThePersonWhoLoadedThem() async throws {
        signIn(1)
        saveCover()
        auth.clearToken()
        signIn(1)
        XCTAssertTrue(hasCover, "the same person again")

        auth.clearToken()
        signIn(2)
        XCTAssertFalse(hasCover, "somebody else after the sign-in expired")

        saveCover()
        api.signOut()
        XCTAssertFalse(hasCover)
    }

    func testACoverThatIsBeingSavedIsRemovedToo() async throws {
        for _ in 1...20 { saveCover() }
        ImageCache.shared.removeAll()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(hasCover)
    }

    // MARK: - Leaving quickly

    func testWaitingPlacesAreSentBeforeSigningOut() async throws {
        signIn(1)
        let account = auth.accountKey!
        let player = AudioPlayerService()
        player.configure(api: api)
        store.savePending(account: account, audiobookId: 7, position: 1200)
        store.savePending(account: account, audiobookId: 8, position: 300)
        serverAnswers(200, Data(#"{"id":7,"title":"Tin Harbour"}"#.utf8))

        await player.prepareForLogout()

        XCTAssertNotNil(asked("/api/audiobooks/7/progress"))
        XCTAssertNotNil(asked("/api/audiobooks/8/progress"))
        XCTAssertEqual(store.pending(account: account), [:])
    }

    /// A server that does not answer holds nobody up.
    func testSigningOutDoesNotWaitForTheServer() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SilentServer.self]
        api = SapphoAPI(authRepository: auth, session: URLSession(configuration: configuration))
        signIn(1)
        let player = AudioPlayerService()
        player.configure(api: api)
        for id in 7...9 { store.savePending(account: auth.accountKey!, audiobookId: id, position: 1200) }

        let start = Date()
        await player.prepareForLogout()
        api.signOut()
        XCTAssertLessThan(Date().timeIntervalSince(start), 7)
        XCTAssertFalse(api.isSignedIn)
    }

    // MARK: - Settings and ratings

    func testANewSkipLengthReachesTheLockScreen() {
        defer { ["skipForwardSeconds", "skipBackwardSeconds"].forEach { UserDefaults.standard.removeObject(forKey: $0) } }
        let player = AudioPlayerService()
        UserDefaults.standard.set(45, forKey: "skipForwardSeconds")
        UserDefaults.standard.set(10, forKey: "skipBackwardSeconds")
        player.updateSkipIntervals()
        XCTAssertEqual(MPRemoteCommandCenter.shared().skipForwardCommand.preferredIntervals, [45])
        XCTAssertEqual(MPRemoteCommandCenter.shared().skipBackwardCommand.preferredIntervals, [10])
    }

    func testARatingIsCleared() async throws {
        signIn(1)
        try await api.deleteRating(audiobookId: 7)
        XCTAssertEqual(asked("/api/ratings/audiobook/7")?.httpMethod, "DELETE")
    }

    // MARK: - Downloads

    private let audio = Data([0, 0, 0, 0x20]) + Data("ftypM4B ".utf8) + Data(count: 200_000)

    private func launch() -> DownloadManager {
        let manager = DownloadManager(root: root, configuration: { Self.mocked })
        manager.configure(api: api)
        return manager
    }

    /// Book 7 as versions without an account left it.
    private func leaveAnOldDownload() throws {
        try audio.write(to: root.appendingPathComponent("7.m4b"))
        try JSONEncoder().encode([DownloadedBookMeta(from: Audiobook(id: 7, title: "Tin Harbour"))])
            .write(to: root.appendingPathComponent("metadata.json"))
    }

    private func titles(_ manager: DownloadManager) -> [String] { manager.downloadedAudiobooks().map(\.title) }

    func testDownloadsFromBeforeStayWithWhoeverIsSignedIn() throws {
        try leaveAnOldDownload()
        signIn(1)
        let manager = launch()
        XCTAssertEqual(titles(manager), ["Tin Harbour"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(manager.localURL(for: 7))), audio)

        signIn(2)
        XCTAssertEqual(titles(manager), [])
        XCTAssertNil(manager.localURL(for: 7))
        XCTAssertFalse(manager.isDownloaded(7))
        XCTAssertEqual(manager.totalDownloadSize(), 0)
        manager.clearAllDownloads()
        XCTAssertEqual(titles(launch()), [])

        signIn(1)
        XCTAssertEqual(titles(manager), ["Tin Harbour"])
        auth.clearToken() // expired: still the same person
        XCTAssertEqual(titles(manager), ["Tin Harbour"])
        XCTAssertEqual(titles(launch()), ["Tin Harbour"])
    }

    func testDownloadsFromBeforeWaitForTheFirstPersonWhoSignsIn() throws {
        try leaveAnOldDownload()
        _ = launch()
        let manager = launch()
        signIn(1)
        XCTAssertEqual(titles(manager), ["Tin Harbour"])
        signIn(2)
        XCTAssertEqual(titles(manager), [])
        XCTAssertEqual(titles(launch()), [], "nor at a later start")
        signIn(1)
        XCTAssertEqual(titles(launch()), ["Tin Harbour"])
    }

    func testDownloadsFromBeforeAreThereWhenTheDiskIsFull() throws {
        try leaveAnOldDownload()
        signIn(1)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path) // nothing can be written
        let manager = launch()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        XCTAssertEqual(titles(manager), ["Tin Harbour"])
        XCTAssertNotNil(manager.localURL(for: 7))
        XCTAssertEqual(titles(launch()), ["Tin Harbour"])
        signIn(2)
        XCTAssertEqual(titles(launch()), [])
    }

    func testTheOwnerOfOldDownloadsIsWrittenOnceThereIsSpace() throws {
        try leaveAnOldDownload()
        signIn(1)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path) // nothing can be written
        let manager = launch()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        api.signOut()
        signIn(2)
        XCTAssertEqual(titles(manager), [])
        XCTAssertEqual(titles(launch()), [], "nor at a later start")
        signIn(1)
        XCTAssertEqual(titles(launch()), ["Tin Harbour"])
    }

    func testAnotherSpellingOfTheAddressIsTheSameAccount() throws {
        try leaveAnOldDownload()
        signIn(1)
        let account = auth.accountKey!
        let manager = launch()
        let user = auth.currentLoginUser!
        for address in ["HTTPS://Books.Example", "https://books.example:443", "https://books.example/"] {
            auth.store(serverURL: URL(string: address)!, token: "t", refreshToken: nil, user: user)
            XCTAssertEqual(auth.accountKey, account, address)
            XCTAssertEqual(titles(manager), ["Tin Harbour"], address)
        }
        for address in ["http://books.example", "https://books.example:8443", "https://books.example/sappho"] {
            auth.store(serverURL: URL(string: address)!, token: "t", refreshToken: nil, user: user)
            XCTAssertNotEqual(auth.accountKey, account, address)
        }
        signIn(1)
    }

    func testPlacesSavedUnderAnotherSpellingAreFound() throws {
        let defaults = UserDefaults(suiteName: "AccountKeyTests-\(UUID().uuidString)")!
        let old = #"{"https://Books.example/|1":{"7":{"position":1200,"updatedAt":5}},"https://books.example|1":{"7":{"position":30,"updatedAt":1}}}"#
        for key in ["localProgressByAccount", "pendingProgressByAccount", "serverPlaceByAccount"] {
            defaults.set(Data(old.utf8), forKey: key)
        }
        let store = ProgressStore(defaults: defaults)
        let account = "https://books.example|1"
        XCTAssertEqual(store.localProgress(account: account, audiobookId: 7)?.position, 1200, "the newer one")
        XCTAssertEqual(store.pending(account: account), [7: 1200])
        XCTAssertEqual(store.knownServerPlace(account: account, audiobookId: 7), 1200)
    }

    func testDownloadsOfOtherSignInsCanBeDeleted() throws {
        try leaveAnOldDownload()
        signIn(1)
        let manager = launch()
        XCTAssertEqual(manager.otherDownloadsSize(), 0)
        signIn(2)
        XCTAssertEqual(manager.otherDownloadsSize(), Int64(audio.count))
        manager.removeOtherDownloads()
        XCTAssertEqual(manager.otherDownloadsSize(), 0)
        signIn(1)
        XCTAssertEqual(titles(manager), [])
    }

    func testDownloadsFromBeforeComeBackAfterAnExpiredSignIn() throws {
        try leaveAnOldDownload()
        signIn(1)
        auth.clearToken()
        let manager = launch()
        signIn(2)
        XCTAssertEqual(titles(manager), [])
        signIn(1)
        XCTAssertEqual(titles(manager), ["Tin Harbour"])
    }

    func testAnOldTaskIsForThePersonWhoStartedIt() {
        signIn(1)
        let manager = launch()
        signIn(2)
        breakOff("7", manager)
        XCTAssertNil(manager.downloads[7])
        XCTAssertNil(manager.resumeDataByBook[7])
        signIn(1)
        breakOff("7", manager)
        XCTAssertEqual(manager.resumeDataByBook[7], partial)
    }

    func testADownloadIsForThePersonWhoMadeIt() async throws {
        signIn(1)
        serverAnswers(200, audio)
        let manager = launch()
        manager.download(audiobook: Audiobook(id: 7, title: "Tin Harbour"))
        try await wait("the download") { manager.isDownloaded(7) }
        XCTAssertEqual(titles(manager), ["Tin Harbour"])
        signIn(2)
        XCTAssertEqual(titles(manager), [])
        XCTAssertNil(manager.localURL(for: 7))
    }

    func testADownloadEndsWhenSomebodyElseSignsIn() async throws {
        signIn(1)
        serverAnswers(200, audio) { request in
            if request.url!.path.hasSuffix("stream") { DispatchQueue.main.sync { self.signIn(2) } }
        }
        let manager = launch()
        manager.download(audiobook: Audiobook(id: 7, title: "Tin Harbour"))
        try await wait("the switch") { auth.token == "token-2" }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(manager.localURL(for: 7))
        XCTAssertNil(manager.downloads[7])
    }

    private let partial = Data("partial".utf8)

    private func breakOff(_ task: String, _ manager: DownloadManager) {
        let broken = URLSession.shared.downloadTask(with: server)
        broken.taskDescription = task
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost,
                            userInfo: [NSURLSessionDownloadTaskResumeData: partial])
        manager.urlSession(.shared, task: broken, didCompleteWithError: error)
    }

    func testABrokenOffDownloadGoesOnWhereItStopped() {
        signIn(1)
        let manager = launch()
        breakOff("7|\(auth.accountKey!)", manager)
        XCTAssertEqual(manager.resumeDataByBook[7], partial)
        guard case .failed = manager.downloads[7] else { return XCTFail("not shown as failed") }
    }

    /// A book that is being downloaded, and nothing arrives.
    private func asking() async throws -> DownloadManager {
        let manager = DownloadManager(root: root, configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [SilentServer.self]
            return configuration
        })
        manager.configure(api: api)
        manager.download(audiobook: Audiobook(id: 7, title: "Tin Harbour"))
        try await Task.sleep(for: .milliseconds(200))
        return manager
    }

    private func end(_ manager: DownloadManager, _ code: Int, _ userInfo: [String: Any] = [:]) {
        let task = URLSession.shared.downloadTask(with: server)
        task.taskDescription = "7|\(auth.accountKey!)"
        manager.urlSession(.shared, task: task, didCompleteWithError: NSError(domain: NSURLErrorDomain, code: code, userInfo: userInfo))
    }

    func testABrokenOffDownloadGoesOnAfterTheAppWasClosed() async throws {
        signIn(1)
        let before = try await asking()
        end(before, NSURLErrorNetworkConnectionLost)

        serverAnswers(200, audio)
        signIn(2)
        let other = launch()
        other.continueBrokenOff()
        XCTAssertNil(other.downloads[7], "somebody else's")

        signIn(1)
        let manager = launch()
        XCTAssertEqual(titles(manager), [])
        manager.continueBrokenOff()
        try await wait("the download") { manager.isDownloaded(7) }
        XCTAssertEqual(titles(manager), ["Tin Harbour"])
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.contains("brokenoff") }, [])
    }

    /// Resume data has the sign-in in it.
    func testTheSignInIsNotWrittenDown() async throws {
        signIn(1)
        let secret = Data("Bearer token-1".utf8)
        let manager = try await asking()
        end(manager, NSURLErrorNetworkConnectionLost, [NSURLSessionDownloadTaskResumeData: secret])
        let name = try XCTUnwrap(FileManager.default.subpathsOfDirectory(atPath: root.path).first { $0.contains("brokenoff") })
        let file = root.appendingPathComponent(name)
        XCTAssertFalse(try Data(contentsOf: file).isEmpty)
        XCTAssertNil(try Data(contentsOf: file).range(of: secret))
        signIn(2)
        XCTAssertEqual(try Data(contentsOf: file), Data(), "gone when they sign out")
    }

    /// The system reports it at the next start.
    func testADownloadEndedBySwipingTheAppAwayGoesOn() async throws {
        signIn(1)
        _ = try await asking()
        serverAnswers(200, audio)
        let manager = launch()
        end(manager, NSURLErrorCancelled, [
            NSURLErrorBackgroundTaskCancelledReasonKey: NSURLErrorCancelledReasonUserForceQuitApplication
        ])
        try await wait("the download") { manager.isDownloaded(7) }
    }

    /// Resume data that is of no use: once more from the beginning.
    func testADownloadThatCannotGoOnStartsOver() async throws {
        let nothing = try PropertyListSerialization.data(fromPropertyList: [String: Any](), format: .xml, options: 0)
        try await startsOver(with: nothing)
    }

    /// The system would crash on it.
    func testDamagedResumeDataStartsOver() async throws {
        try await startsOver(with: partial)
    }

    private func startsOver(with resumeData: Data) async throws {
        signIn(1)
        let before = try await asking()
        end(before, NSURLErrorNetworkConnectionLost, [NSURLSessionDownloadTaskResumeData: resumeData])
        serverAnswers(200, audio)
        let manager = launch()
        manager.continueBrokenOff()
        try await wait("the download") { manager.isDownloaded(7) }
    }

    func testAFullDiskIsNotTriedAgainAtEachStart() async throws {
        signIn(1)
        let before = try await asking()
        end(before, NSURLErrorCannotWriteToFile)
        let manager = launch()
        manager.continueBrokenOff()
        XCTAssertNil(manager.downloads[7])
    }

    func testACancelledDownloadStaysCancelled() async throws {
        signIn(1)
        let before = try await asking()
        end(before, NSURLErrorNetworkConnectionLost)
        before.cancelDownload(audiobookId: 7)
        let manager = launch()
        manager.continueBrokenOff()
        XCTAssertNil(manager.downloads[7])
    }

    /// Written next to the old list and then put in its place, so that there is
    /// a whole one at any moment.
    func testTheListOfDownloadsIsReplacedInOneStep() throws {
        try leaveAnOldDownload()
        signIn(1)
        let manager = launch()
        let list = try XCTUnwrap(manager.localURL(for: 7)).deletingLastPathComponent().appendingPathComponent("metadata.json")
        let file = { try FileManager.default.attributesOfItem(atPath: list.path)[.systemFileNumber] as? Int }
        let before = try file()
        manager.updatePosition(audiobookId: 7, position: 60)
        XCTAssertNotNil(before)
        XCTAssertNotEqual(try file(), before)
    }

    func testADownloadedBookStaysFinishedOffline() {
        var meta = DownloadedBookMeta(from: Audiobook(id: 7, title: "Tin Harbour"))
        meta.lastPosition = 0
        meta.completed = 1
        XCTAssertEqual(meta.toAudiobook().progress?.isCompleted, true)
    }

    // MARK: - App Store

    func testThePrivacyManifestIsInTheApp() throws {
        let file = try XCTUnwrap(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let manifest = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any]
        let apis = manifest?["NSPrivacyAccessedAPITypes"] as? [[String: Any]]
        XCTAssertEqual(apis?.first?["NSPrivacyAccessedAPITypeReasons"] as? [String], ["CA92.1"])
    }
}

private final class SilentServer: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}
