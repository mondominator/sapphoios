import XCTest
@testable import Sappho

/// Unit tests for the pure decision rules behind the audit fixes.
final class PlaybackPolicyTests: XCTestCase {

    // MARK: - AuthFailurePolicy (403 handling)

    func test403NeverClearsTheSession() {
        XCTAssertFalse(AuthFailurePolicy.shouldClearSession(statusCode: 403, retriedWithFreshToken: false))
        XCTAssertFalse(AuthFailurePolicy.shouldClearSession(statusCode: 403, retriedWithFreshToken: true))
    }

    func test401ClearsUnlessTheTokenWasJustRefreshed() {
        XCTAssertTrue(AuthFailurePolicy.shouldClearSession(statusCode: 401, retriedWithFreshToken: false))
        XCTAssertFalse(AuthFailurePolicy.shouldClearSession(statusCode: 401, retriedWithFreshToken: true))
    }

    func testOtherErrorsNeverClearTheSession() {
        for status in [400, 404, 409, 500, 503] {
            XCTAssertFalse(AuthFailurePolicy.shouldClearSession(statusCode: status, retriedWithFreshToken: false), "\(status)")
        }
    }

    func testMustChangePasswordIsRecognised() {
        let body = #"{"error":"Password change required","must_change_password":true}"#.data(using: .utf8)!
        XCTAssertTrue(AuthFailurePolicy.isPasswordChangeRequired(statusCode: 403, body: body))
        XCTAssertFalse(AuthFailurePolicy.isPasswordChangeRequired(statusCode: 401, body: body))
        let admin = #"{"error":"Admin access required"}"#.data(using: .utf8)!
        XCTAssertFalse(AuthFailurePolicy.isPasswordChangeRequired(statusCode: 403, body: admin))
        XCTAssertFalse(AuthFailurePolicy.isPasswordChangeRequired(statusCode: 403, body: Data()))
    }

    // MARK: - PlaybackCompletionPolicy (finished threshold)

    func testEndNearTheKnownDurationIsAGenuineFinish() {
        XCTAssertTrue(PlaybackCompletionPolicy.isGenuineEnd(position: 36_000, knownDuration: 36_000))
        XCTAssertTrue(PlaybackCompletionPolicy.isGenuineEnd(position: 35_950, knownDuration: 36_000))
        XCTAssertTrue(PlaybackCompletionPolicy.isGenuineEnd(position: 35_940, knownDuration: 36_000))
    }

    func testEarlyEndIsNotAFinish() {
        // Part 1 of a 10-hour multi-file book ends at 1 hour.
        XCTAssertFalse(PlaybackCompletionPolicy.isGenuineEnd(position: 3_600, knownDuration: 36_000))
        XCTAssertFalse(PlaybackCompletionPolicy.isGenuineEnd(position: 35_900, knownDuration: 36_000))
    }

    func testUnknownDurationIsNeverAFinish() {
        XCTAssertFalse(PlaybackCompletionPolicy.isGenuineEnd(position: 3_600, knownDuration: nil))
        XCTAssertFalse(PlaybackCompletionPolicy.isGenuineEnd(position: 3_600, knownDuration: 0))
    }

    func testKnownDurationComesFromTheServerNotTheFile() {
        XCTAssertEqual(PlaybackCompletionPolicy.knownDuration(bookDuration: 36_000, chapters: nil), 36_000)
        let chapters = [
            Chapter(id: 1, audiobookId: 1, chapterNumber: 1, startTime: 0, duration: 1_000, title: nil),
            Chapter(id: 2, audiobookId: 1, chapterNumber: 2, startTime: 1_000, duration: 500, title: nil)
        ]
        XCTAssertEqual(PlaybackCompletionPolicy.knownDuration(bookDuration: nil, chapters: chapters), 1_500)
        XCTAssertNil(PlaybackCompletionPolicy.knownDuration(bookDuration: nil, chapters: nil))
    }

    // MARK: - ProgressReconciler (newer wins)

    private let serverStamp = "2026-10-06 12:00:00" // UTC

    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    func testNewerLocalPositionWins() {
        let local = LocalProgress(position: 5_000, updatedAt: date("2026-10-06T13:00:00Z"))
        XCTAssertEqual(ProgressReconciler.resolve(serverPosition: 100, serverUpdatedAt: serverStamp, local: local), 5_000)
    }

    func testNewerServerPositionWinsEvenWhenItIsEarlier() {
        // Another device rewound since this device last saved.
        let local = LocalProgress(position: 5_000, updatedAt: date("2026-10-06T11:00:00Z"))
        XCTAssertEqual(ProgressReconciler.resolve(serverPosition: 100, serverUpdatedAt: serverStamp, local: local), 100)
    }

    func testServerTimestampIsUTC() {
        // 12:30Z local vs 12:00 server: local is newer only if the server
        // string is read as UTC.
        let local = LocalProgress(position: 7, updatedAt: date("2026-10-06T12:30:00Z"))
        XCTAssertEqual(ProgressReconciler.resolve(serverPosition: 9, serverUpdatedAt: serverStamp, local: local), 7)
    }

    func testMissingDataFallsBackSensibly() {
        let local = LocalProgress(position: 400, updatedAt: Date())
        XCTAssertEqual(ProgressReconciler.resolve(serverPosition: nil, serverUpdatedAt: nil, local: local), 400)
        XCTAssertEqual(ProgressReconciler.resolve(serverPosition: 300, serverUpdatedAt: serverStamp, local: nil), 300)
        // No usable server timestamp: the further position.
        XCTAssertEqual(ProgressReconciler.resolve(serverPosition: 300, serverUpdatedAt: nil, local: local), 400)
        XCTAssertEqual(ProgressReconciler.resolve(serverPosition: 900, serverUpdatedAt: "garbage", local: local), 900)
        // Pre-1.0.1 untimed local position.
        XCTAssertEqual(ProgressReconciler.resolve(serverPosition: 300, serverUpdatedAt: serverStamp, local: nil, untimedLocal: 800), 800)
    }

    func testParsesISOTimestamps() {
        XCTAssertNotNil(ProgressReconciler.parseServerTimestamp("2026-10-06T12:00:00Z"))
        XCTAssertNotNil(ProgressReconciler.parseServerTimestamp("2026-10-06T12:00:00.123Z"))
        XCTAssertNil(ProgressReconciler.parseServerTimestamp(nil))
    }

    // MARK: - InterruptionPolicy / PlayRequestPolicy

    func testInterruptionResumeNeedsBothSignals() {
        XCTAssertTrue(InterruptionPolicy.shouldResume(systemSaysShouldResume: true, wasPlaying: true))
        XCTAssertFalse(InterruptionPolicy.shouldResume(systemSaysShouldResume: true, wasPlaying: false))
        XCTAssertFalse(InterruptionPolicy.shouldResume(systemSaysShouldResume: false, wasPlaying: true))
        XCTAssertFalse(InterruptionPolicy.shouldResume(systemSaysShouldResume: false, wasPlaying: false))
    }

    func testPlayOnTheLoadedBookResumes() {
        XCTAssertTrue(PlayRequestPolicy.shouldResumeLoadedBook(loadedBookId: 42, requestedBookId: 42, explicitStart: nil))
        XCTAssertFalse(PlayRequestPolicy.shouldResumeLoadedBook(loadedBookId: 42, requestedBookId: 42, explicitStart: 600))
        XCTAssertFalse(PlayRequestPolicy.shouldResumeLoadedBook(loadedBookId: 7, requestedBookId: 42, explicitStart: nil))
        XCTAssertFalse(PlayRequestPolicy.shouldResumeLoadedBook(loadedBookId: nil, requestedBookId: 42, explicitStart: nil))
    }

    // MARK: - DownloadValidator

    func testOnly200And206AreAccepted() {
        XCTAssertTrue(DownloadValidator.validateResponse(statusCode: 200).isValid)
        XCTAssertTrue(DownloadValidator.validateResponse(statusCode: 206).isValid)
        for status in [401, 403, 404, 409, 500] {
            XCTAssertFalse(DownloadValidator.validateResponse(statusCode: status).isValid, "\(status)")
        }
        XCTAssertFalse(DownloadValidator.validateResponse(statusCode: nil).isValid)
    }

    func testErrorBodiesAndTinyFilesAreRejected() {
        let json = #"{"error":"Invalid or expired token"}"#.data(using: .utf8)!
        XCTAssertFalse(DownloadValidator.validateFile(size: Int64(json.count), expectedLength: nil, leadingBytes: json).isValid)
        // Even a large JSON/HTML body is not audio.
        XCTAssertFalse(DownloadValidator.validateFile(size: 500_000, expectedLength: nil, leadingBytes: Data("<html>".utf8)).isValid)
        let audio = Data([0x00, 0x00, 0x00, 0x20, 0x66, 0x74, 0x79, 0x70])
        XCTAssertFalse(DownloadValidator.validateFile(size: 1_000, expectedLength: nil, leadingBytes: audio).isValid)
        XCTAssertTrue(DownloadValidator.validateFile(size: 50_000_000, expectedLength: nil, leadingBytes: audio).isValid)
    }

    func testTruncatedTransferIsRejected() {
        let audio = Data([0x49, 0x44, 0x33]) // "ID3"
        XCTAssertFalse(DownloadValidator.validateFile(size: 40_000_000, expectedLength: 50_000_000, leadingBytes: audio).isValid)
        XCTAssertTrue(DownloadValidator.validateFile(size: 50_000_000, expectedLength: 50_000_000, leadingBytes: audio).isValid)
    }

    func testShortAudioIsRejected() {
        XCTAssertFalse(DownloadValidator.validateDuration(actual: 3_600, expected: 36_000).isValid)
        XCTAssertTrue(DownloadValidator.validateDuration(actual: 35_990, expected: 36_000).isValid)
        // An MP3 whose length AVFoundation estimates a few percent short is kept.
        XCTAssertTrue(DownloadValidator.validateDuration(actual: 34_500, expected: 36_000).isValid)
        XCTAssertFalse(DownloadValidator.validateDuration(actual: 30_000, expected: 36_000).isValid)
        XCTAssertTrue(DownloadValidator.validateDuration(actual: nil, expected: 36_000).isValid)
        XCTAssertTrue(DownloadValidator.validateDuration(actual: 3_600, expected: nil).isValid)
    }

    func testStalenessUsesTheRecordedServerSize() {
        // Recorded at download time and unchanged: fresh, even if the DB value
        // differs from the bytes on disk.
        XCTAssertFalse(DownloadValidator.isStale(recordedServerSize: 100, localSize: 98, currentServerSize: 100))
        // Server file replaced or merged.
        XCTAssertTrue(DownloadValidator.isStale(recordedServerSize: 100, localSize: 100, currentServerSize: 250))
        // Old download (nothing recorded): part 1 of a multi-file book vs the summed size.
        XCTAssertTrue(DownloadValidator.isStale(recordedServerSize: nil, localSize: 100, currentServerSize: 250))
        XCTAssertFalse(DownloadValidator.isStale(recordedServerSize: nil, localSize: 250, currentServerSize: 250))
        // Server size unknown: can't tell, keep it.
        XCTAssertFalse(DownloadValidator.isStale(recordedServerSize: 100, localSize: 100, currentServerSize: nil))
    }

    func testStalenessFallsBackToETagThenLength() {
        XCTAssertTrue(DownloadValidator.isStale(recordedETag: "\"1-2\"", localSize: 1, streamETag: "\"3-4\"", streamLength: 1))
        XCTAssertFalse(DownloadValidator.isStale(recordedETag: "\"1-2\"", localSize: 1, streamETag: "\"1-2\"", streamLength: 9))
        XCTAssertTrue(DownloadValidator.isStale(recordedETag: nil, localSize: 100, streamETag: "\"x\"", streamLength: 250))
        XCTAssertFalse(DownloadValidator.isStale(recordedETag: nil, localSize: 100, streamETag: nil, streamLength: nil))
    }

    // MARK: - ProgressStore (per-account queue)

    func testQueueIsScopedToTheAccount() {
        let defaults = UserDefaults(suiteName: "ProgressStoreTests-\(UUID().uuidString)")!
        let store = ProgressStore(defaults: defaults)
        store.savePending(account: "https://a|1", audiobookId: 42, position: 500)

        XCTAssertEqual(store.pending(account: "https://a|1"), [42: 500])
        XCTAssertTrue(store.pending(account: "https://a|2").isEmpty, "user B must not see user A's queue")
        XCTAssertTrue(store.pending(account: "https://b|1").isEmpty, "another server must not see it either")

        store.clear(account: "https://a|1")
        XCTAssertTrue(store.pending(account: "https://a|1").isEmpty, "logout clears the queue")
    }

    func testQueueKeepsTheLatestPositionAndRemovesEntries() {
        let defaults = UserDefaults(suiteName: "ProgressStoreTests-\(UUID().uuidString)")!
        let store = ProgressStore(defaults: defaults)
        store.savePending(account: "acct", audiobookId: 1, position: 100)
        store.savePending(account: "acct", audiobookId: 1, position: 300)
        store.savePending(account: "acct", audiobookId: 2, position: 200)
        store.removePending(account: "acct", audiobookId: 1)
        store.removePending(account: "acct", audiobookId: 99)
        XCTAssertEqual(store.pending(account: "acct"), [2: 200])
    }

    func testLegacyQueueMigratesToTheSignedInAccountOnly() {
        let defaults = UserDefaults(suiteName: "ProgressStoreTests-\(UUID().uuidString)")!
        defaults.set(["42": 500], forKey: ProgressStore.legacyPendingKey)
        let store = ProgressStore(defaults: defaults)

        store.migrateLegacyPending(to: "acct")
        XCTAssertEqual(store.pending(account: "acct"), [42: 500])
        XCTAssertNil(defaults.dictionary(forKey: ProgressStore.legacyPendingKey))

        defaults.set(["7": 70], forKey: ProgressStore.legacyPendingKey)
        store.migrateLegacyPending(to: nil)
        XCTAssertNil(defaults.dictionary(forKey: ProgressStore.legacyPendingKey), "signed out: dropped, not kept for the next account")
        XCTAssertEqual(store.pending(account: "acct"), [42: 500])
    }

    func testLocalProgressRoundTrips() {
        let defaults = UserDefaults(suiteName: "ProgressStoreTests-\(UUID().uuidString)")!
        let store = ProgressStore(defaults: defaults)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        store.saveLocal(account: "acct", audiobookId: 5, position: 1234, at: when)
        XCTAssertEqual(store.localProgress(account: "acct", audiobookId: 5), LocalProgress(position: 1234, updatedAt: when))
        XCTAssertNil(store.localProgress(account: "other", audiobookId: 5))
    }

    // MARK: - ClientInfo

    func testDeviceNameIsPercentEncodedToASCII() {
        let encoded = ClientInfo.encodeHeaderValue("Mondo\u{2019}s iPhone")
        XCTAssertEqual(encoded, "Mondo%E2%80%99s iPhone")
        XCTAssertEqual(ClientInfo.encodeHeaderValue("100% iPad"), "100%25 iPad")
        XCTAssertEqual(ClientInfo.encodeHeaderValue("Plain-Name_1.0"), "Plain-Name_1.0")
    }
}

/// The must_change_password flow at the API layer.
final class MustChangePasswordTests: XCTestCase {
    private var authRepo: AuthRepository!
    private var api: SapphoAPI!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        authRepo = AuthRepository()
        authRepo.clear()
        let user = try! JSONDecoder().decode(LoginUser.self, from: #"{"id":3,"username":"new","is_admin":0}"#.data(using: .utf8)!)
        authRepo.store(serverURL: URL(string: "https://sappho.test.com")!, token: "t", refreshToken: nil, user: user)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        api = SapphoAPI(authRepository: authRepo, session: URLSession(configuration: config))
    }

    override func tearDown() {
        authRepo.clear()
        MockURLProtocol.reset()
        super.tearDown()
    }

    func testForbiddenPasswordGateRaisesTheFlagAndKeepsTheSession() async {
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!,
             #"{"error":"Password change required","must_change_password":true}"#.data(using: .utf8)!)
        }
        XCTAssertFalse(authRepo.mustChangePassword)

        _ = try? await api.getInProgress()

        XCTAssertTrue(authRepo.mustChangePassword)
        XCTAssertTrue(authRepo.isAuthenticated)
    }

    func testAdminOnly403DoesNotRaiseTheFlag() async {
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!,
             #"{"error":"Admin access required"}"#.data(using: .utf8)!)
        }
        _ = try? await api.getUsers()
        XCTAssertFalse(authRepo.mustChangePassword)
        XCTAssertTrue(authRepo.isAuthenticated)
    }

    func testFlagFromLoginPersistsAndClearsOnLogout() {
        let user = try! JSONDecoder().decode(LoginUser.self, from: #"{"id":3,"username":"new","is_admin":0}"#.data(using: .utf8)!)
        authRepo.store(serverURL: URL(string: "https://sappho.test.com")!, token: "t", refreshToken: nil, user: user, mustChangePassword: true)
        XCTAssertTrue(AuthRepository().mustChangePassword, "a relaunch must still show the change-password screen")
        XCTAssertEqual(authRepo.accountKey, "https://sappho.test.com|3")

        authRepo.clear()
        XCTAssertFalse(AuthRepository().mustChangePassword)
        XCTAssertNil(authRepo.accountKey)
    }
}

// MARK: - Where a seek lands

final class PositionMathTests: XCTestCase {

    private func chapter(start: Double, duration: Double?) -> Chapter {
        Chapter(id: 1, audiobookId: 1, chapterNumber: 1, startTime: start, duration: duration, title: nil)
    }

    func testTheServersLengthWinsAndThePlayersFillsIn() {
        XCTAssertEqual(PositionMath.bookLength(stored: 3600, item: 120), 3600)
        XCTAssertEqual(PositionMath.bookLength(stored: nil, item: 120), 120)
        XCTAssertEqual(PositionMath.bookLength(stored: 0, item: 120), 120)
        for unknown in [nil, TimeInterval.nan, .infinity, 0, -1] {
            XCTAssertEqual(PositionMath.bookLength(stored: nil, item: unknown), 0)
        }
    }

    func testTheBarCoversTheChapterOrTheBook() {
        XCTAssertEqual(PositionMath.barLength(chapter: nil, bookLength: 3600), 3600)
        XCTAssertEqual(PositionMath.barLength(chapter: chapter(start: 600, duration: 300), bookLength: 3600), 300)
        XCTAssertEqual(PositionMath.barLength(chapter: chapter(start: 600, duration: 300), bookLength: 0), 300,
                       "a chapter knows its length without the book's")
        XCTAssertEqual(PositionMath.barLength(chapter: chapter(start: 3000, duration: nil), bookLength: 3600), 600)
    }

    func testTheBarHasNoLengthWhileItIsUnknown() {
        XCTAssertNil(PositionMath.barLength(chapter: nil, bookLength: 0))
        XCTAssertNil(PositionMath.barLength(chapter: chapter(start: 3000, duration: nil), bookLength: 0),
                     "the last chapter: 0 - 3000 is not a length")
        XCTAssertNil(PositionMath.barLength(chapter: chapter(start: 0, duration: 0), bookLength: 0))
    }

    func testADragLandsInsideTheBar() {
        XCTAssertEqual(PositionMath.seekTarget(fraction: 0.5, start: 0, length: 3600), 1800)
        XCTAssertEqual(PositionMath.seekTarget(fraction: 0.5, start: 600, length: 300), 750)
        XCTAssertEqual(PositionMath.seekTarget(elapsed: 900, start: 600, length: 300), 900, "not past the bar's end")
        XCTAssertEqual(PositionMath.fraction(elapsed: 150, length: 300), 0.5)
    }

    func testADragDoesNothingWhileTheLengthIsUnknown() {
        XCTAssertNil(PositionMath.seekTarget(fraction: 0.5, start: 0, length: nil))
        XCTAssertNil(PositionMath.seekTarget(fraction: 0.5, start: 3000, length: nil))
        XCTAssertNil(PositionMath.seekTarget(elapsed: 90, start: 0, length: nil))
        XCTAssertEqual(PositionMath.fraction(elapsed: 90, length: nil), 0)
    }

    func testSkippingForwardNeverGoesBack() {
        XCTAssertEqual(PositionMath.skipForwardTarget(from: 100, seconds: 30, bookLength: 3600), 130)
        XCTAssertEqual(PositionMath.skipForwardTarget(from: 3590, seconds: 30, bookLength: 3600), 3600)
        XCTAssertEqual(PositionMath.skipForwardTarget(from: 100, seconds: 30, bookLength: 0), 130)
        XCTAssertEqual(PositionMath.skipForwardTarget(from: 3700, seconds: 30, bookLength: 3600), 3700,
                       "the stored length is shorter than the audio")
    }
}

// MARK: - Keeping the place across devices

final class KeepYourPlacePolicyTests: XCTestCase {
    private let finishedAt = ISO8601DateFormatter().date(from: "2026-10-06T12:00:00Z")!

    private func server(_ position: Int, completed: Int = 0, at stamp: String) throws -> Sappho.Progress {
        try JSONDecoder().decode(Sappho.Progress.self, from: Data(
            #"{"position":\#(position),"completed":\#(completed),"updated_at":"\#(stamp)"}"#.utf8))
    }

    private func answer(
        _ claim: PlaceClaim, startedAt: Int? = 3600, position: Int = 3600, isPaused: Bool = false, server: Sappho.Progress?
    ) -> PlaceAnswer {
        PlacePolicy.answer(claim, startedAt: startedAt, position: position, isPaused: isPaused, server: server, knownDuration: 36_000)
    }

    private let stamp = "2026-10-06 12:00:00"

    func testOnlyAPlaceTheServerDidNotHaveBeforeIsNewer() throws {
        let sent = PlaceClaim(here: 3600, known: 3600)
        XCTAssertEqual(answer(sent, server: try server(3600, at: stamp)), .stay)
        XCTAssertEqual(answer(sent, server: try server(5000, at: stamp)), .move(5000))
        XCTAssertEqual(answer(sent, server: try server(1000, at: stamp)), .move(1000), "went back elsewhere")
        XCTAssertEqual(answer(sent, server: nil), .move(0), "cleared elsewhere")
        XCTAssertEqual(answer(sent, server: try server(0, completed: 1, at: stamp)), .move(0), "finished elsewhere")

        // Skipped back while paused: the server's place is this phone's own.
        let skipped = PlaceClaim(here: 3570, known: 3600)
        XCTAssertEqual(answer(skipped, startedAt: 3570, position: 3570, server: try server(3600, at: stamp)), .stay)
        // Sent without an answer.
        let lost = PlaceClaim(here: 3700, isUnsent: true, known: 3600, pending: 3650)
        XCTAssertEqual(answer(lost, startedAt: 3700, position: 3700, server: try server(3650, at: stamp)), .stay)
    }

    func testListeningTheServerWasNotToldAboutCounts() throws {
        let offline = PlaceClaim(here: 3600, isUnsent: true)
        XCTAssertEqual(answer(offline, server: nil), .stay, "only ever heard offline")
        XCTAssertEqual(answer(offline, server: try server(1000, at: stamp)), .stay)
        XCTAssertEqual(answer(offline, server: try server(5000, at: stamp)), .move(5000))
        XCTAssertEqual(
            answer(PlaceClaim(here: 3600, isUnsent: true, known: 3000), server: try server(0, completed: 1, at: stamp)),
            .move(0), "nothing is further than finished"
        )
        XCTAssertEqual(answer(PlaceClaim(), startedAt: 0, position: 2, server: try server(5000, at: stamp)), .move(5000), "new here")
    }

    func testAnUpdateDoesNotGoBackToTheLastPlaceSent() throws {
        let updated = PlaceClaim(here: 3600)
        XCTAssertEqual(PlacePolicy.place(updated, server: try server(3580, at: stamp), knownDuration: 36_000), 3600)
        XCTAssertEqual(PlacePolicy.place(updated, server: try server(3500, at: stamp), knownDuration: 36_000), 3500)
        XCTAssertEqual(PlacePolicy.place(updated, server: try server(3620, at: stamp), knownDuration: 36_000), 3620)
        let known = PlaceClaim(here: 3600, known: 3600)
        XCTAssertEqual(PlacePolicy.place(known, server: try server(3580, at: stamp), knownDuration: 36_000), 3580)
    }

    func testWhoIsListeningIsNotMoved() throws {
        let claim = PlaceClaim(here: 3600, known: 3600)
        XCTAssertEqual(answer(claim, position: 3610, server: try server(5000, at: stamp)), .move(5000))
        XCTAssertEqual(answer(claim, position: 3660, server: try server(5000, at: stamp)), .wait)
        XCTAssertEqual(answer(claim, startedAt: nil, server: try server(5000, at: stamp)), .wait)
        XCTAssertEqual(answer(claim, position: 5001, server: try server(5000, at: stamp)), .stay, "passed it")
        XCTAssertEqual(answer(claim, position: 3660, server: try server(3600, at: stamp)), .stay, "nothing happened there")
    }

    func testANewBookStaysWhereItIs() throws {
        for server in [nil, try server(0, at: stamp)] {
            XCTAssertEqual(answer(PlaceClaim(), startedAt: 30, position: 30, isPaused: true, server: server), .stay)
            XCTAssertEqual(answer(PlaceClaim(), startedAt: 30, position: 3600, server: server), .stay)
        }
    }

    func testWhoHasListenedIsNeverMovedBack() throws {
        let claim = PlaceClaim(here: 1000, known: 1000)
        for isPaused in [false, true] {
            for elsewhere in [try server(985, at: stamp), try server(0, completed: 1, at: stamp), nil] {
                XCTAssertEqual(answer(claim, startedAt: 1000, position: 4600, isPaused: isPaused, server: elsewhere), .stay)
            }
        }
        let further = try server(5000, at: stamp)
        XCTAssertEqual(answer(claim, startedAt: 1000, position: 4600, server: further), .wait)
        XCTAssertEqual(answer(claim, startedAt: 1000, position: 4600, isPaused: true, server: further), .move(5000))
        XCTAssertEqual(
            answer(claim, startedAt: 1000, position: 1005, isPaused: true, server: try server(985, at: stamp)), .move(985),
            "has only just started"
        )
    }

    func testOnlyListeningEndsAChapter() {
        let chapters = [0.0, 100, 200].enumerated().map {
            Chapter(id: $0.offset, audiobookId: 1, chapterNumber: $0.offset + 1, startTime: $0.element, duration: 100, title: nil)
        }
        XCTAssertEqual(ChapterPolicy.chapter(at: 99, in: chapters)?.id, 0)
        XCTAssertEqual(ChapterPolicy.chapter(at: 99.95, in: chapters)?.id, 1, "a seek to its start may land a hair before")
        XCTAssertTrue(ChapterPolicy.hasEnded(chapters[0], now: chapters[1]))
        XCTAssertFalse(ChapterPolicy.hasEnded(chapters[1], now: chapters[1]))
        XCTAssertFalse(ChapterPolicy.hasEnded(chapters[1], now: chapters[0]))
        XCTAssertFalse(ChapterPolicy.hasEnded(nil, now: chapters[0]))
    }

    func testWhatPlayedOnHeadphonesDoesNotGoOnFromTheSpeaker() {
        XCTAssertTrue(InterruptionPolicy.staysPaused(afterDisconnect: [.builtInSpeaker]))
        XCTAssertTrue(InterruptionPolicy.staysPaused(afterDisconnect: [.builtInReceiver]))
        XCTAssertFalse(InterruptionPolicy.staysPaused(afterDisconnect: [.bluetoothHFP]), "the headset took the call")
    }

    func testWhatTheServerWasNotToldAbout() {
        let store = ProgressStore(defaults: UserDefaults(suiteName: "ProgressStoreTests-\(UUID().uuidString)")!)
        XCTAssertFalse(store.isUnsent(account: "a", audiobookId: 1))
        store.saveLocal(account: "a", audiobookId: 1, position: 50)
        XCTAssertTrue(store.isUnsent(account: "a", audiobookId: 1))
        store.serverHas(50, account: "a", audiobookId: 1)
        XCTAssertFalse(store.isUnsent(account: "a", audiobookId: 1))
        XCTAssertNil(store.knownServerPlace(account: "b", audiobookId: 1))
        store.savePending(account: "a", audiobookId: 1, position: 50)
        XCTAssertTrue(store.isUnsent(account: "a", audiobookId: 1))
        store.clear(account: "a")
        XCTAssertNil(store.knownServerPlace(account: "a", audiobookId: 1))
    }

    func testAFinishedBookStartsOverFromItsEndOnly() {
        XCTAssertEqual(ReplayPolicy.startPosition(35_999, completed: true, knownDuration: 36_000), 0)
        XCTAssertEqual(ReplayPolicy.startPosition(1_200, completed: true, knownDuration: 36_000), 1_200, "already listening again")
        XCTAssertEqual(ReplayPolicy.startPosition(35_999, completed: false, knownDuration: 36_000), 35_999)
        XCTAssertEqual(ReplayPolicy.startPosition(35_999, completed: true, knownDuration: nil), 35_999)
    }

    func testAWaitingFinishGivesWayToListeningElsewhereSince() throws {
        func sends(_ progress: Sappho.Progress?, known: Int? = 1_200) -> Bool {
            PendingFinishPolicy.shouldSend(known: known, server: progress, knownDuration: 36_000)
        }
        XCTAssertTrue(sends(nil))
        XCTAssertTrue(sends(try server(1_200, at: stamp)))
        XCTAssertFalse(sends(try server(5_000, at: stamp)))
        XCTAssertFalse(sends(try server(5_000, at: stamp), known: nil))
        XCTAssertTrue(sends(try server(35_980, at: stamp)), "this phone's last position, sent without an answer")
        XCTAssertTrue(sends(try server(0, at: stamp)), "only put up next")
    }

    func testTheQueueKeepsAFinishWhenListeningAgain() {
        let store = ProgressStore(defaults: UserDefaults(suiteName: "ProgressStoreTests-\(UUID().uuidString)")!)
        store.savePending(account: "a", audiobookId: 1, position: 35_000)
        XCTAssertNil(store.pendingFinish(account: "a", audiobookId: 1))
        store.savePendingFinish(account: "a", audiobookId: 1, at: finishedAt)
        XCTAssertEqual(store.pending(account: "a"), [1: 0], "the place before the end is over")
        store.savePending(account: "a", audiobookId: 1, position: 40)
        XCTAssertEqual(store.pending(account: "a"), [1: 40])
        XCTAssertEqual(store.pendingFinish(account: "a", audiobookId: 1), finishedAt)
        store.removePending(account: "a", audiobookId: 1)
        XCTAssertNil(store.pendingFinish(account: "a", audiobookId: 1))
    }

    func testAQueueSavedByAnOlderVersionIsRead() {
        let defaults = UserDefaults(suiteName: "ProgressStoreTests-\(UUID().uuidString)")!
        defaults.set(Data(#"{"a":{"7":{"position":50,"updatedAt":1}}}"#.utf8), forKey: "pendingProgressByAccount")
        XCTAssertEqual(ProgressStore(defaults: defaults).pending(account: "a"), [7: 50])
    }

    func testTheTypeOfADownloadedFile() {
        func type(_ bytes: [UInt8]) -> String? { DownloadedFileType.mimeType(leadingBytes: Data(bytes)) }
        func type(_ text: String) -> String? { type(Array(text.utf8)) }
        XCTAssertEqual(type("ID3\u{4}"), "audio/mpeg")
        XCTAssertEqual(type([0xFF, 0xFB, 0x90, 0x00]), "audio/mpeg")
        XCTAssertEqual(type([0xFF, 0xF3, 0x90, 0x00]), "audio/mpeg")
        XCTAssertEqual(type([0xFF, 0xF1, 0x50, 0x80]), "audio/aac")
        XCTAssertEqual(type("fLaC"), "audio/flac")
        XCTAssertEqual(type("RIFF1234WAVE"), "audio/wav")
        XCTAssertEqual(type("FORM1234AIFF"), "audio/aiff")
        XCTAssertEqual(type("OggS"), "audio/ogg")
        XCTAssertNil(type([0, 0, 0, 0x20] + Array("ftypM4B ".utf8)), "an m4b is named right")
        XCTAssertNil(type([]))
    }
}
