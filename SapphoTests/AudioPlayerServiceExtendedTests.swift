import AVFoundation
import os
import XCTest
@testable import Sappho

@MainActor
final class AudioPlayerServiceExtendedTests: XCTestCase {

    private var playerService: AudioPlayerService!

    private let skipForwardKey = "skipForwardSeconds"
    private let skipBackwardKey = "skipBackwardSeconds"
    private let rewindOnResumeKey = "rewindOnResume"
    private let lastAudiobookIdKey = "lastPlayedAudiobookId"
    private let lastPositionKey = "lastPlayedPosition"
    private let pendingSyncKey = "pendingProgressSync"

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: skipForwardKey)
        UserDefaults.standard.removeObject(forKey: skipBackwardKey)
        UserDefaults.standard.removeObject(forKey: rewindOnResumeKey)
        UserDefaults.standard.removeObject(forKey: lastAudiobookIdKey)
        UserDefaults.standard.removeObject(forKey: lastPositionKey)
        UserDefaults.standard.removeObject(forKey: pendingSyncKey)
    }

    override func tearDown() {
        playerService = nil
        UserDefaults.standard.removeObject(forKey: skipForwardKey)
        UserDefaults.standard.removeObject(forKey: skipBackwardKey)
        UserDefaults.standard.removeObject(forKey: rewindOnResumeKey)
        UserDefaults.standard.removeObject(forKey: lastAudiobookIdKey)
        UserDefaults.standard.removeObject(forKey: lastPositionKey)
        UserDefaults.standard.removeObject(forKey: pendingSyncKey)
        super.tearDown()
    }

    // MARK: - Skip Seconds Configuration

    func testDefaultSkipForwardSecondsIsZeroInUserDefaults() {
        // When no value is stored, UserDefaults.integer returns 0
        let value = UserDefaults.standard.integer(forKey: skipForwardKey)
        XCTAssertEqual(value, 0, "Default skip forward should be 0 (unset) in UserDefaults")
    }

    func testDefaultSkipBackwardSecondsIsZeroInUserDefaults() {
        let value = UserDefaults.standard.integer(forKey: skipBackwardKey)
        XCTAssertEqual(value, 0, "Default skip backward should be 0 (unset) in UserDefaults")
    }

    func testSetCustomSkipForwardSecondsPersists() {
        UserDefaults.standard.set(45, forKey: skipForwardKey)
        let value = UserDefaults.standard.integer(forKey: skipForwardKey)
        XCTAssertEqual(value, 45, "Custom skip forward should persist")
    }

    func testSetCustomSkipBackwardSecondsPersists() {
        UserDefaults.standard.set(10, forKey: skipBackwardKey)
        let value = UserDefaults.standard.integer(forKey: skipBackwardKey)
        XCTAssertEqual(value, 10, "Custom skip backward should persist")
    }

    func testConfigureSkipSecondsStoresToUserDefaults() {
        // Simulate what the settings UI does via AppStorage
        UserDefaults.standard.set(60, forKey: skipForwardKey)
        UserDefaults.standard.set(20, forKey: skipBackwardKey)

        XCTAssertEqual(UserDefaults.standard.integer(forKey: skipForwardKey), 60)
        XCTAssertEqual(UserDefaults.standard.integer(forKey: skipBackwardKey), 20)

        // Verify the player service reads these values (used in setupRemoteCommands)
        playerService = AudioPlayerService()
        // The service should not crash when initialized with custom skip values
    }

    func testSkipForwardUsesStoredSeconds() {
        UserDefaults.standard.set(45, forKey: skipForwardKey)
        playerService = AudioPlayerService()
        // skipForward with no player should not crash
        playerService.skipForward(seconds: TimeInterval(45))
    }

    func testSkipBackwardUsesStoredSeconds() {
        UserDefaults.standard.set(10, forKey: skipBackwardKey)
        playerService = AudioPlayerService()
        playerService.position = 50
        // skipBackward with no player should not crash
        playerService.skipBackward(seconds: TimeInterval(10))
    }

    // MARK: - Rewind on Resume

    func testDefaultRewindOnResumeIsZero() {
        let value = UserDefaults.standard.integer(forKey: rewindOnResumeKey)
        XCTAssertEqual(value, 0, "Default rewind on resume should be 0 (disabled)")
    }

    func testRewindOnResumePersistence() {
        UserDefaults.standard.set(5, forKey: rewindOnResumeKey)
        let value = UserDefaults.standard.integer(forKey: rewindOnResumeKey)
        XCTAssertEqual(value, 5, "Rewind on resume value should persist")
    }

    func testRewindOnResumeReadByService() {
        // Set a rewind value before creating the service
        UserDefaults.standard.set(10, forKey: rewindOnResumeKey)
        playerService = AudioPlayerService()

        // resume() reads rewindOnResume from UserDefaults;
        // without a player it won't seek, but should not crash
        playerService.resume()
    }

    func testRewindOnResumeDisabledWhenZero() {
        UserDefaults.standard.set(0, forKey: rewindOnResumeKey)
        playerService = AudioPlayerService()
        // With rewind set to 0, resume should proceed without rewind logic
        playerService.resume()
    }

    // MARK: - Pending Progress Sync

    func testSavePendingProgressSyncStoresData() {
        // Simulate what savePendingSync does (it is private, so we test via UserDefaults directly)
        var pending: [String: Int] = [:]
        pending["42"] = 1200
        UserDefaults.standard.set(pending, forKey: pendingSyncKey)

        let stored = UserDefaults.standard.dictionary(forKey: pendingSyncKey) as? [String: Int]
        XCTAssertNotNil(stored)
        XCTAssertEqual(stored?["42"], 1200)
    }

    func testClearPendingProgressSyncRemovesData() {
        var pending: [String: Int] = ["42": 1200, "7": 300]
        UserDefaults.standard.set(pending, forKey: pendingSyncKey)

        // Remove one entry
        pending.removeValue(forKey: "42")
        UserDefaults.standard.set(pending, forKey: pendingSyncKey)

        let stored = UserDefaults.standard.dictionary(forKey: pendingSyncKey) as? [String: Int]
        XCTAssertNil(stored?["42"], "Cleared entry should be nil")
        XCTAssertEqual(stored?["7"], 300, "Other entries should remain")
    }

    func testClearAllPendingProgressSync() {
        let pending: [String: Int] = ["42": 1200]
        UserDefaults.standard.set(pending, forKey: pendingSyncKey)

        UserDefaults.standard.removeObject(forKey: pendingSyncKey)

        let stored = UserDefaults.standard.dictionary(forKey: pendingSyncKey)
        XCTAssertNil(stored, "All pending sync data should be cleared")
    }

    func testPendingProgressSyncRetrieval() {
        let pending: [String: Int] = ["1": 100, "2": 200, "3": 300]
        UserDefaults.standard.set(pending, forKey: pendingSyncKey)

        let stored = UserDefaults.standard.dictionary(forKey: pendingSyncKey) as? [String: Int] ?? [:]
        XCTAssertEqual(stored.count, 3)
        XCTAssertEqual(stored["1"], 100)
        XCTAssertEqual(stored["2"], 200)
        XCTAssertEqual(stored["3"], 300)
    }

    func testPendingProgressSyncReturnsEmptyWhenNone() {
        let stored = UserDefaults.standard.dictionary(forKey: pendingSyncKey) as? [String: Int] ?? [:]
        XCTAssertTrue(stored.isEmpty, "Should return empty dict when no pending syncs exist")
    }

    // Queue semantics (save / overwrite / remove / per-account scoping) are
    // covered by ProgressStore tests in PlaybackPolicyTests.

    func testSyncPendingProgressDoesNotCrashWithoutAPI() {
        let pending: [String: Int] = ["42": 500]
        UserDefaults.standard.set(pending, forKey: pendingSyncKey)

        playerService = AudioPlayerService()
        // syncPendingProgress without api configured should not crash
        playerService.syncPendingProgress()
    }

    // MARK: - Last Played Tracking

    func testLastPlayedAudiobookIdFromUserDefaults() {
        UserDefaults.standard.set(42, forKey: lastAudiobookIdKey)
        let storedId = UserDefaults.standard.integer(forKey: lastAudiobookIdKey)
        XCTAssertEqual(storedId, 42)
    }

    func testLastPlayedPositionFromUserDefaults() {
        UserDefaults.standard.set(1500, forKey: lastPositionKey)
        let storedPosition = UserDefaults.standard.integer(forKey: lastPositionKey)
        XCTAssertEqual(storedPosition, 1500)
    }

    func testLastPlayedDefaultsToZeroWhenNotSet() {
        let storedId = UserDefaults.standard.integer(forKey: lastAudiobookIdKey)
        let storedPosition = UserDefaults.standard.integer(forKey: lastPositionKey)
        XCTAssertEqual(storedId, 0)
        XCTAssertEqual(storedPosition, 0)
    }

    func testStopClearsLastPlayedFromUserDefaults() {
        UserDefaults.standard.set(42, forKey: lastAudiobookIdKey)
        UserDefaults.standard.set(1500, forKey: lastPositionKey)

        playerService = AudioPlayerService()
        playerService.stop()

        let storedId = UserDefaults.standard.integer(forKey: lastAudiobookIdKey)
        let storedPosition = UserDefaults.standard.integer(forKey: lastPositionKey)
        XCTAssertEqual(storedId, 0, "stop() should clear lastPlayedAudiobookId")
        XCTAssertEqual(storedPosition, 0, "stop() should clear lastPlayedPosition")
    }

    // MARK: - Chapter Navigation

    func testJumpToChapterDoesNotCrashWithoutPlayer() {
        playerService = AudioPlayerService()
        let chapter = Chapter(
            id: 1,
            audiobookId: 10,
            chapterNumber: 1,
            startTime: 120.0,
            duration: 300.0,
            title: "Chapter 1"
        )
        // jumpToChapter should not crash even without a player
        playerService.jumpToChapter(chapter)
    }

    func testJumpToChapterWithZeroStartTime() {
        playerService = AudioPlayerService()
        let chapter = Chapter(
            id: 1,
            audiobookId: 10,
            chapterNumber: 1,
            startTime: 0.0,
            duration: 600.0,
            title: "Prologue"
        )
        playerService.jumpToChapter(chapter)
    }

    // MARK: - Multiple Sleep Timer Interactions

    func testSetSleepTimerAfterEndOfChapter() {
        playerService = AudioPlayerService()

        // First set end-of-chapter timer
        playerService.setSleepTimerEndOfChapter()
        XCTAssertTrue(playerService.sleepAtEndOfChapter)
        XCTAssertEqual(playerService.sleepTimerRemaining, -1)

        // Now set a timed timer -- should replace end-of-chapter
        playerService.setSleepTimer(minutes: 15)
        XCTAssertFalse(playerService.sleepAtEndOfChapter, "Timed timer should clear end-of-chapter flag")
        XCTAssertEqual(playerService.sleepTimerRemaining, 900, "Should be set to 15 minutes")
    }

    func testCancelSleepTimerClearsSleepAtEndOfChapter() {
        playerService = AudioPlayerService()

        playerService.setSleepTimerEndOfChapter()
        XCTAssertTrue(playerService.sleepAtEndOfChapter)

        playerService.cancelSleepTimer()
        XCTAssertFalse(playerService.sleepAtEndOfChapter, "Cancel should clear sleepAtEndOfChapter")
        XCTAssertNil(playerService.sleepTimerRemaining, "Cancel should clear remaining time")
    }

    func testMultipleSleepTimerReplacements() {
        playerService = AudioPlayerService()

        // Set 30 min timer
        playerService.setSleepTimer(minutes: 30)
        XCTAssertEqual(playerService.sleepTimerRemaining, 1800)

        // Replace with end-of-chapter
        playerService.setSleepTimerEndOfChapter()
        XCTAssertTrue(playerService.sleepAtEndOfChapter)
        XCTAssertEqual(playerService.sleepTimerRemaining, -1)

        // Replace with 5 min timer
        playerService.setSleepTimer(minutes: 5)
        XCTAssertFalse(playerService.sleepAtEndOfChapter)
        XCTAssertEqual(playerService.sleepTimerRemaining, 300)

        // Cancel everything
        playerService.cancelSleepTimer()
        XCTAssertNil(playerService.sleepTimerRemaining)
        XCTAssertFalse(playerService.sleepAtEndOfChapter)
    }

    func testSetSleepTimerZeroMinutes() {
        playerService = AudioPlayerService()
        playerService.setSleepTimer(minutes: 0)
        XCTAssertEqual(playerService.sleepTimerRemaining, 0, "0 minutes should set 0 seconds remaining")
    }
}

// MARK: - Unknown length, and "not finished" after all

@MainActor
final class UnknownLengthAndNotFinishedTests: XCTestCase {
    private let keys = ["lastPlayedAudiobookId", "lastPlayedPosition", "pendingProgressByAccount", "localProgressByAccount", "serverPlaceByAccount"]
    private var authRepo: AuthRepository!
    private var api: SapphoAPI!
    private var player: AudioPlayerService!
    private var account = ""

    override func setUp() async throws {
        try await super.setUp()
        MockURLProtocol.reset()
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        authRepo = AuthRepository()
        authRepo.clear()
        let user = try JSONDecoder().decode(LoginUser.self, from: Data(#"{"id":1,"username":"u","is_admin":0}"#.utf8))
        authRepo.store(serverURL: URL(string: "https://sappho.test.com")!, token: "t", refreshToken: nil, user: user)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        api = SapphoAPI(authRepository: authRepo, session: URLSession(configuration: config))
        player = AudioPlayerService()
        player.configure(api: api)
        account = try XCTUnwrap(api.accountKey)
    }

    override func tearDown() async throws {
        player = nil
        authRepo.clear()
        MockURLProtocol.reset()
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        try await super.tearDown()
    }

    private func answer(_ body: String, toPathEnding suffix: String) {
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
             Data((request.url!.path.hasSuffix(suffix) ? body : "[]").utf8))
        }
    }

    func testSkippingForwardWithAnUnknownLengthGoesForward() async throws {
        player.currentAudiobook = Audiobook(id: 42, title: "Book")
        player.position = 100
        player.skipForward(seconds: 30)

        let deadline = Date().addingTimeInterval(3)
        while player.position == 100, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(player.position, 130)
    }

    func testABookWithoutALengthDoesNotKeepTheLastOnes() async {
        UserDefaults.standard.set(42, forKey: "lastPlayedAudiobookId")
        player.duration = 600
        answer(#"{"id":42,"title":"Book"}"#, toPathEnding: "audiobooks/42")

        await player.restoreLastPlayed()

        XCTAssertEqual(player.currentAudiobook?.id, 42)
        XCTAssertEqual(player.duration, 0)
    }

    /// The book ended, so the player and the offline queue are at its end.
    /// Either would finish it again.
    func testNotFinishedMovesEverythingBackToTheServersPlace() async throws {
        let store = ProgressStore()
        store.savePending(account: account, audiobookId: 42, position: 35_990)
        store.savePending(account: account, audiobookId: 7, position: 50)
        store.saveLocal(account: account, audiobookId: 42, position: 35_990)
        player.currentAudiobook = Audiobook(id: 42, title: "Book", duration: 36_000)
        player.position = 35_990
        answer(#"{"position":1200,"completed":0}"#, toPathEnding: "audiobooks/42/finished")

        let place = try await player.markNotFinished(audiobookId: 42)

        XCTAssertEqual(place.position, 1200)
        XCTAssertFalse(place.isCompleted)
        XCTAssertEqual(player.position, 1200)
        XCTAssertEqual(store.pending(account: account), [7: 50], "only this book leaves the queue")
        XCTAssertEqual(store.localProgress(account: account, audiobookId: 42)?.position, 1200)
    }

    func testNotFinishedDoesNotMoveSomebodyWhoIsListening() async throws {
        player.currentAudiobook = Audiobook(id: 42, title: "Book", duration: 36_000)
        player.position = 500
        player.isPlaying = true
        answer(#"{"position":1200,"completed":0}"#, toPathEnding: "audiobooks/42/finished")

        _ = try await player.markNotFinished(audiobookId: 42)

        XCTAssertEqual(player.position, 500)
    }

    func testAFailedCallChangesNothing() async {
        let store = ProgressStore()
        store.savePending(account: account, audiobookId: 42, position: 35_990)
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }
        do {
            _ = try await player.markNotFinished(audiobookId: 42)
            XCTFail("Should have thrown")
        } catch {}
        XCTAssertEqual(store.pending(account: account), [42: 35_990])
    }
}

// MARK: - Keeping the place across devices

/// A downloaded 60 s MP3 in the real player, and a server that remembers.
@MainActor
final class KeepYourPlaceTests: XCTestCase {
    private let keys = ["lastPlayedAudiobookId", "lastPlayedPosition", "pendingProgressByAccount", "localProgressByAccount", "serverPlaceByAccount", "rewindOnResume"]
    private let bookId = 9_870_042
    private let store = ProgressStore()
    private var authRepo: AuthRepository!
    private var api: SapphoAPI!
    private var player: AudioPlayerService!
    private var account = ""
    private static var lastUser = 0
    private var file: URL!
    /// The book as the server answers it; nil is no connection.
    private var serverBook: String?

    override func setUp() async throws {
        try await super.setUp()
        MockURLProtocol.reset()
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        authRepo = AuthRepository()
        authRepo.clear()
        // Somebody else each time: a request still on its way when a test ends
        // must not put a place in the next one's queue.
        Self.lastUser += 1
        let user = try JSONDecoder().decode(LoginUser.self, from: Data(#"{"id":\#(Self.lastUser),"username":"u","is_admin":0}"#.utf8))
        authRepo.store(serverURL: URL(string: "http://127.0.0.1:9")!, token: "t", refreshToken: nil, user: user)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        api = SapphoAPI(authRepository: authRepo, session: URLSession(configuration: config))
        player = AudioPlayerService()
        player.configure(api: api)
        account = try XCTUnwrap(api.accountKey)

        // Silence: 2300 frames of 26 ms, 32 kbit/s mono.
        let frame = Data([0xFF, 0xFB, 0x10, 0xC4]) + Data(count: 100)
        let downloads = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        file = downloads.appendingPathComponent("\(bookId).m4b")
        try Data((0..<2300).flatMap { _ in frame }).write(to: file)

        let path = "/api/audiobooks/\(bookId)"
        MockURLProtocol.requestHandler = { [unowned self] request in
            let isPlace = request.url!.path == path + "/progress"
            let body = request.httpMethod == "POST" ? self.body(of: request) : [:]
            if isPlace, request.httpMethod == "POST" {
                let place = "\(body["position"] ?? "-") \(body["completed"] ?? "-") \(body["isReplay"] as? Bool ?? false)"
                self.sentPlaces.withLock { $0.append(place) }
            }
            guard let book = self.serverBook else { throw URLError(.notConnectedToInternet) }
            if request.httpMethod == "DELETE" { self.sentPlaces.withLock { $0.append("DELETE " + request.url!.lastPathComponent) } }
            if request.url!.path == path + "/finished" {
                self.serverBook = self.bookJSON(1200, secondsAgo: -1)
                let answer = Data(#"{"position":1200,"completed":0}"#.utf8)
                return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, answer)
            }
            if isPlace, request.httpMethod == "DELETE" {
                self.serverBook = self.clearedBook
            } else if isPlace, request.httpMethod == "POST" {
                let position = body["position"] as? Int ?? 0
                let has = (try? self.book(book))?.progress?.position ?? 0
                if body["isReplay"] as? Bool != true || position > has {
                    self.serverBook = self.bookJSON(position, completed: body["completed"] as? Int ?? 0, secondsAgo: -1)
                }
            }
            let answer = request.url!.path == path ? book : request.url!.path.hasSuffix("chapters") ? "[]"
                : request.url!.path.hasSuffix("audiobooks/7") ? #"{"id":7,"title":"Another"}"# : "{}"
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(answer.utf8))
        }
    }

    override func tearDown() async throws {
        player.stop(syncProgress: false)
        player = nil
        authRepo.clear()
        MockURLProtocol.reset()
        try? FileManager.default.removeItem(at: file)
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        try await super.tearDown()
    }

    private func bookJSON(_ position: Int, completed: Int = 0, secondsAgo: TimeInterval) -> String {
        let stamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-secondsAgo))
        return #"{"id":\#(bookId),"title":"Book","duration":60,"progress":{"position":\#(position),"completed":\#(completed),"updated_at":"\#(stamp)"}}"#
    }

    private var clearedBook: String { #"{"id":\#(bookId),"title":"Book","duration":60,"progress":null}"# }

    private func body(of request: URLRequest) -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func book(_ json: String) throws -> Audiobook {
        try JSONDecoder().decode(Audiobook.self, from: Data(json.utf8))
    }

    /// The positions sent, as "position completed replay".
    private var sent: [String] {
        get { sentPlaces.withLock { $0 } }
        set { sentPlaces.withLock { $0 = newValue } }
    }
    private let sentPlaces = OSAllocatedUnfairLock(initialState: [String]())

    private func wait(_ what: String, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !done() {
            guard Date() < deadline else { return XCTFail("not in time: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func settle() async throws { try await Task.sleep(for: .milliseconds(300)) }

    private func disconnectHeadphones() {
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil, userInfo: [
            AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        ])
    }

    private func beginCall() {
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue
        ])
    }

    /// Loaded at 1:00:00 and paused, as the server knows it.
    private func loadPaused() async throws {
        UserDefaults.standard.set(bookId, forKey: "lastPlayedAudiobookId")
        serverBook = bookJSON(3600, secondsAgo: 600).replacingOccurrences(of: #""duration":60"#, with: #""duration":36000"#)
        await player.restoreLastPlayed()
        XCTAssertEqual(player.position, 3600)
    }

    func testAPausedPlayerStaysQuiet() async throws {
        try await loadPaused()
        disconnectHeadphones()
        beginCall()
        player.pause()
        player.stop()
        try await settle()
        XCTAssertEqual(sent, [])
        let saved = try XCTUnwrap(store.localProgress(account: account, audiobookId: bookId))
        XCTAssertLessThan(saved.updatedAt, Date().addingTimeInterval(-500), "nor is the old place the newest one here")
    }

    func testHeadphonesPulledOutWhilePlayingSendThePlaceOnce() async throws {
        try await loadPaused()
        player.isPlaying = true
        disconnectHeadphones()
        beginCall()
        try await wait("the position") { !sent.isEmpty }
        player.stop()
        try await settle()
        XCTAssertEqual(sent, ["3600 0 false"])
    }

    func testAChapterPickedWhilePausedIsKept() async throws {
        try await loadPaused()
        await player.seek(to: 3585)
        await player.seek(to: 7200)
        try await settle()
        XCTAssertEqual(sent.last, "7200 0 false")
        XCTAssertEqual(store.localProgress(account: account, audiobookId: bookId)?.position, 7200)
    }

    func testADownloadedMP3Plays() async throws {
        serverBook = bookJSON(0, secondsAgo: 600)
        await player.play(audiobook: try book(serverBook!), startPosition: 10)
        XCTAssertEqual(player.streamMode, .localFile)
        try await wait("playback") { player.position > 10.5 }
        XCTAssertNil(player.playbackError)
        XCTAssertTrue(player.isPlaying)
    }

    func testPlayAfterAPauseGoesOnWhereAnotherDeviceStopped() async throws {
        serverBook = bookJSON(5, secondsAgo: 600)
        await player.play(audiobook: try book(serverBook!))
        player.pause()
        try await settle()
        sent = []
        player.trustedPause = 0

        serverBook = bookJSON(40, secondsAgo: -60)
        player.resume()
        try await wait("the newer place") { player.position >= 40 }
        player.pause()
        try await wait("the position") { !sent.isEmpty }
        XCTAssertEqual(sent.filter { !$0.hasPrefix("4") }, [], "the old place is not sent")
    }

    /// Without an answer from the server the place may be an old one.
    func testAPlaceTheServerHasNotConfirmedOnlyMovesForward() async throws {
        serverBook = nil
        await player.play(audiobook: try book(bookJSON(5, secondsAgo: 600)))
        player.pause()
        try await wait("the queue") { store.pending(account: account)[bookId] != nil }
        XCTAssertEqual(sent, [], "it is asked first")
    }

    func testClearedProgressStaysCleared() async throws {
        try await loadPaused()
        let stale = try book(serverBook!)
        store.saveLocal(account: account, audiobookId: bookId, position: 3600)
        store.savePending(account: account, audiobookId: bookId, position: 3600)
        serverBook = #"{"id":\#(bookId),"title":"Book","duration":36000,"progress":null}"#

        try await player.clearProgress(audiobookId: bookId)

        XCTAssertEqual(player.position, 0)
        XCTAssertEqual(store.pending(account: account), [:])
        player.stop()
        try await settle()
        XCTAssertEqual(sent, ["DELETE progress"])

        // Also from a copy of the book that was fetched before.
        for copy in [try book(serverBook!), stale] {
            await player.play(audiobook: copy)
            XCTAssertLessThan(player.position, 3)
            player.stop(syncProgress: false)
        }
    }

    func testAFailedClearKeepsTheProgress() async throws {
        try await loadPaused()
        store.savePending(account: account, audiobookId: bookId, position: 3600)
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }
        do {
            try await player.clearProgress(audiobookId: bookId)
            XCTFail("Should have thrown")
        } catch {}
        XCTAssertEqual(player.position, 3600)
        XCTAssertEqual(store.pending(account: account), [bookId: 3600])
    }

    func testAFinishedBookStartsOver() async throws {
        serverBook = bookJSON(50, secondsAgo: 600)
        let copy = try book(serverBook!)
        await player.play(audiobook: copy)
        player.position = 59.9
        player.handlePlaybackEnd()
        XCTAssertEqual(player.position, 0)
        try await wait("the finish") { !sent.isEmpty }

        player.stop()
        try await settle()
        XCTAssertEqual(sent, ["0 1 false"], "the end is not sent as a place")
        XCTAssertEqual(store.pending(account: account), [:])

        await player.play(audiobook: copy)
        XCTAssertLessThan(player.position, 3)
    }

    func testABookLeftAtItsEndStartsOver() async throws {
        serverBook = bookJSON(59, completed: 1, secondsAgo: 600)
        await player.play(audiobook: try book(serverBook!))
        await player.refreshAfterImmediateStart(audiobookId: bookId, timeout: 5)
        XCTAssertLessThan(player.position, 5)
    }

    func testABookFinishedOfflineIsRecordedLater() async throws {
        try await loadPaused()
        serverBook = nil
        player.position = 35_999
        player.isPlaying = true
        player.handlePlaybackEnd()
        try await wait("the attempt") { !sent.isEmpty }
        try await settle()
        XCTAssertNotNil(store.pendingFinish(account: account, audiobookId: bookId))

        sent = []
        serverBook = bookJSON(3600, secondsAgo: 600)
        player.syncPendingProgress()
        try await wait("the queue") { store.pending(account: account).isEmpty }
        XCTAssertEqual(sent, ["0 1 false"])
    }

    func testMarkedFinishedOfflineIsRecordedLater() async throws {
        try await loadPaused()
        serverBook = nil
        try await player.markFinished(audiobookId: bookId)
        XCTAssertEqual(player.position, 0)
        XCTAssertNotNil(store.pendingFinish(account: account, audiobookId: bookId))

        sent = []
        serverBook = bookJSON(3600, secondsAgo: 600)
        player.syncPendingProgress()
        try await wait("the queue") { store.pending(account: account).isEmpty }
        XCTAssertEqual(sent, ["0 1 false"])
    }

    private func long(_ json: String) -> String {
        json.replacingOccurrences(of: #""duration":60"#, with: #""duration":36000"#)
    }

    /// The connection is back, and everything that waited has been dealt with.
    private func reconnect(_ book: String) async throws {
        sent = []
        serverBook = book
        player.syncPendingProgress()
        try await wait("the queue") { store.pending(account: account).isEmpty }
        try await settle()
    }

    func testClearedOfflineIsRecordedLater() async throws {
        try await loadPaused()
        serverBook = nil
        try await player.clearProgress(audiobookId: bookId)
        XCTAssertEqual(player.position, 0)

        // Also when the app was closed meanwhile.
        player.stop(syncProgress: false)
        player = AudioPlayerService()
        player.configure(api: api)
        try await reconnect(long(bookJSON(3600, secondsAgo: 600)))
        XCTAssertEqual(sent, ["DELETE progress"])
        XCTAssertEqual(store.localProgress(account: account, audiobookId: bookId)?.position, 0)
    }

    func testABookNeverHeardHereIsClearedOffline() async throws {
        serverBook = nil
        try await player.clearProgress(audiobookId: bookId, shown: Progress(position: 3600, completed: 0))
        try await reconnect(long(bookJSON(3600, secondsAgo: 600)))
        XCTAssertEqual(sent, ["DELETE progress"])
    }

    func testClearingOfflineDoesNotUndoListeningElsewhere() async throws {
        try await loadPaused()
        serverBook = nil
        try await player.clearProgress(audiobookId: bookId)
        try await reconnect(long(bookJSON(5000, secondsAgo: -60)))
        XCTAssertEqual(sent, [])
        XCTAssertEqual(player.position, 5000)
    }

    /// The last place got through, but its answer did not.
    func testClearedOfflineAfterAPlaceThatArrivedUnanswered() async throws {
        try await loadPaused()
        serverBook = nil
        store.savePending(account: account, audiobookId: bookId, position: 3700)
        try await player.clearProgress(audiobookId: bookId)
        try await reconnect(long(bookJSON(3700, secondsAgo: 1)))
        XCTAssertEqual(sent, ["DELETE progress"])
        XCTAssertEqual(player.position, 0)
    }

    /// Going back to the end would only finish it again.
    func testHeardToTheEndAndNotFinishedOfflineStartsOver() async throws {
        try await loadPaused()
        store.serverHas(35_990, account: account, audiobookId: bookId)
        serverBook = nil
        player.position = 35_999
        player.isPlaying = true
        player.handlePlaybackEnd()
        try await wait("the finish") { store.pendingFinish(account: account, audiobookId: bookId) != nil }
        _ = try await player.markNotFinished(audiobookId: bookId)
        try await reconnect(long(bookJSON(35_990, secondsAgo: 60)))
        XCTAssertEqual(sent, ["DELETE progress"])
        XCTAssertEqual(player.position, 0)
    }

    func testWhatIsHeardAfterClearingOfflineIsKept() async throws {
        try await loadPaused()
        serverBook = nil
        try await player.clearProgress(audiobookId: bookId)
        store.savePending(account: account, audiobookId: bookId, position: 40)
        try await reconnect(long(bookJSON(3600, secondsAgo: 600)))
        XCTAssertEqual(sent, ["DELETE progress", "40 0 false"])
    }

    func testNotFinishedOfflineGoesToTheServersPlaceLater() async throws {
        try await loadPaused()
        try await player.markFinished(audiobookId: bookId)
        serverBook = nil
        let place = try await player.markNotFinished(audiobookId: bookId)
        XCTAssertFalse(place.isCompleted)
        try await reconnect(long(bookJSON(0, completed: 1, secondsAgo: 600)))
        XCTAssertEqual(sent, ["DELETE finished"])
        XCTAssertEqual(player.position, 1200)
        XCTAssertEqual(store.localProgress(account: account, audiobookId: bookId)?.position, 1200)
    }

    /// The server hears of neither: it still has the book as it was.
    func testFinishedAndNotFinishedOfflineChangeNothing() async throws {
        try await loadPaused()
        serverBook = nil
        try await player.markFinished(audiobookId: bookId)
        let place = try await player.markNotFinished(audiobookId: bookId)
        XCTAssertEqual(place.position, 3600)
        XCTAssertEqual(player.position, 3600)
        XCTAssertNil(store.pendingFinish(account: account, audiobookId: bookId))
        try await reconnect(long(bookJSON(3600, secondsAgo: 600)))
        XCTAssertEqual(sent, [])
        XCTAssertEqual(player.position, 3600)
    }

    func testNotFinishedOfflineDoesNotUndoAFinishElsewhereSince() async throws {
        serverBook = nil
        _ = try await player.markNotFinished(audiobookId: bookId, shown: Progress(position: 0, completed: 1))
        try await reconnect(long(bookJSON(0, completed: 1, secondsAgo: -600)))
        XCTAssertEqual(sent, [])
    }

    func testAFinishFromBeforeDoesNotUndoListeningElsewhere() async throws {
        store.savePendingFinish(account: account, audiobookId: bookId, at: Date().addingTimeInterval(-3600))
        serverBook = bookJSON(1200, secondsAgo: 60).replacingOccurrences(of: #""duration":60"#, with: #""duration":36000"#)
        player.syncPendingProgress()
        try await wait("the queue") { store.pending(account: account).isEmpty }
        XCTAssertEqual(sent, [])
    }

    // MARK: Sequences that lost a place

    /// The book was heard here until `position` and paused, and the server knows.
    private func pausedAt(_ position: TimeInterval) async throws {
        serverBook = bookJSON(Int(position), secondsAgo: 600)
        await player.play(audiobook: try book(serverBook!), startPosition: position)
        player.pause()
        try await wait("the position") { !sent.isEmpty }
        try await settle()
        sent = []
        player.trustedPause = 0
    }

    private func endCall() {
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
            AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
            AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue
        ])
    }

    private let chapters = [0.0, 20, 40].enumerated().map {
        Chapter(id: $0.offset, audiobookId: 9_870_042, chapterNumber: $0.offset + 1, startTime: $0.element, duration: 20, title: nil)
    }

    func testAFailedCheckIsMadeAgain() async throws {
        try await pausedAt(5)
        let elsewhere = bookJSON(40, secondsAgo: 0)
        serverBook = nil
        player.resume()
        try await wait("playback") { player.position > 5.5 }
        player.pause()
        try await settle()
        sent = []

        serverBook = elsewhere
        player.resume()
        try await wait("the newer place") { player.position >= 40 }
        XCTAssertEqual(sent, [])
    }

    func testTheServerIsAskedBeforeAPlaceIsSent() async throws {
        try await pausedAt(30)
        serverBook = bookJSON(10, secondsAgo: -60)
        player.resume()
        player.pause()
        try await wait("the other place") { player.position < 15 }
        try await settle()
        XCTAssertEqual(sent, [])
    }

    func testSkippingBackWhilePausedIsKept() async throws {
        try await pausedAt(40)
        player.skipBackward(seconds: 30)
        try await wait("the skip") { player.position < 15 }
        try await settle()
        XCTAssertEqual(store.localProgress(account: account, audiobookId: bookId)?.position, 10)
        XCTAssertEqual(sent, ["10 0 false"])
    }

    func testThePhonesOwnPlaceOnTheServerMovesNobody() async throws {
        try await pausedAt(40)
        MockURLProtocol.delay = { $0.httpMethod == "POST" ? 2 : 0 } // the skip has not arrived yet
        player.skipBackward(seconds: 30)
        try await wait("the skip") { player.position < 15 }
        player.resume()
        try await settle()
        try await settle()
        XCTAssertLessThan(player.position, 20)
    }

    func testAPlaceFromAnOldScreenDoesNotBeatANewerOne() async throws {
        try await pausedAt(5)
        store.saveLocal(account: account, audiobookId: bookId, position: 5, at: Date().addingTimeInterval(-600))
        serverBook = bookJSON(40, secondsAgo: 60)
        await player.play(audiobook: try book(bookJSON(20, secondsAgo: 300)))
        try await wait("the newer place") { player.position >= 40 }
    }

    func testABookClearedElsewhereStartsOver() async throws {
        try await pausedAt(30)
        serverBook = clearedBook
        player.resume()
        try await wait("the start") { player.position < 10 }
    }

    func testABookHeardOnlyOfflineKeepsItsPlace() async throws {
        store.saveLocal(account: account, audiobookId: bookId, position: 30)
        serverBook = clearedBook
        await player.play(audiobook: try book(clearedBook))
        await player.refreshAfterImmediateStart(audiobookId: bookId, timeout: 5)
        XCTAssertGreaterThanOrEqual(player.position, 29)
    }

    func testAPickedPlaceBeatsALateAnswer() async throws {
        try await pausedAt(5)
        serverBook = bookJSON(50, secondsAgo: -60)
        MockURLProtocol.delay = { $0.httpMethod == "GET" ? 0.6 : 0 }
        player.resume()
        try await wait("playback") { player.isPlaying }
        try await Task.sleep(for: .milliseconds(100))
        await player.seek(to: 20)
        try await Task.sleep(for: .seconds(1))
        XCTAssertLessThan(player.position, 30)
        XCTAssertGreaterThanOrEqual(player.position, 20)
    }

    func testPlayWhilePlayingDoesNotRewind() async throws {
        UserDefaults.standard.set(10, forKey: "rewindOnResume")
        serverBook = bookJSON(30, secondsAgo: 600)
        await player.play(audiobook: try book(serverBook!), startPosition: 30)
        player.resume()
        try await settle()
        XCTAssertGreaterThanOrEqual(player.position, 29.5)
        XCTAssertTrue(player.isPlaying)
    }

    func testPauseCancelsAPlayOnItsWay() async throws {
        UserDefaults.standard.set(10, forKey: "rewindOnResume")
        try await pausedAt(30)
        player.resume()
        player.pause()
        try await settle()
        XCTAssertFalse(player.isPlaying)
    }

    func testSkipsOnALongPausedPhoneDoNotAddUp() async throws {
        try await loadPaused()
        player.trustedPause = 0
        serverBook = bookJSON(9000, secondsAgo: -60).replacingOccurrences(of: #""duration":60"#, with: #""duration":36000"#)
        MockURLProtocol.delay = { _ in 0.3 }
        for _ in 0..<5 {
            player.skipForward(seconds: 30)
            try await Task.sleep(for: .milliseconds(30))
        }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(sent, [])
        XCTAssertEqual(player.position, 9000)
    }

    func testGoingToAnotherChapterIsNotTheEndOfOne() async throws {
        serverBook = bookJSON(5, secondsAgo: 600)
        await player.play(audiobook: try book(serverBook!).withChapters(chapters), startPosition: 5)
        try await wait("the chapter") { player.currentChapter?.id == 0 }
        player.setSleepTimerEndOfChapter()
        player.jumpToChapter(chapters[2])
        try await wait("the other chapter") { player.position > 40.6 || !player.isPlaying }
        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(player.sleepAtEndOfChapter)
    }

    func testTheEndOfAChapterStillStopsPlayback() async throws {
        serverBook = bookJSON(19, secondsAgo: 600)
        await player.play(audiobook: try book(serverBook!).withChapters(chapters), startPosition: 18.5)
        player.setSleepTimerEndOfChapter()
        try await wait("the end of the chapter") { !player.isPlaying }
        XCTAssertLessThan(player.position, 22)
        XCTAssertFalse(player.sleepAtEndOfChapter)
    }

    func testASeekDoesNotOutliveItsBook() async throws {
        try await pausedAt(5)
        let seek = Task { await player.seek(to: 50) }
        await Task.yield()
        player.stop(syncProgress: false)
        await seek.value
        XCTAssertEqual(player.position, 0)
    }

    func testAnOlderSaveDoesNotLandAfterClearing() async throws {
        serverBook = bookJSON(30, secondsAgo: 600)
        await player.play(audiobook: try book(serverBook!), startPosition: 30)
        var isFirst = true
        MockURLProtocol.delay = { request in
            guard request.httpMethod == "POST" else { return 0 }
            defer { isFirst = false }
            return isFirst ? 1.5 : 0
        }
        player.pause()
        try await settle()
        player.resume()
        player.pause()
        try await settle()
        try await player.clearProgress(audiobookId: bookId)
        try await Task.sleep(for: .seconds(2))
        XCTAssertNil(try book(serverBook!).progress)
        XCTAssertEqual(player.position, 0)
    }

    func testTheQueueGoesOutWhenAnotherPlaceGotThrough() async throws {
        store.savePending(account: account, audiobookId: 7, position: 1200)
        try await pausedAt(30)
        try await wait("the queue") { store.pending(account: account).isEmpty }
    }

    func testTheQueueGoesOutWhenTheNetworkReturns() async throws {
        store.savePending(account: account, audiobookId: 7, position: 1200)
        serverBook = clearedBook
        NetworkMonitor.shared.onReturn?()
        try await wait("the queue") { store.pending(account: account).isEmpty }
    }

    func testAWaitingPlaceDoesNotUndoANewerOne() async throws {
        store.savePending(account: account, audiobookId: bookId, position: 30)
        store.serverHas(20, account: account, audiobookId: bookId)
        serverBook = bookJSON(0, completed: 1, secondsAgo: 60)
        player.syncPendingProgress()
        try await wait("the queue") { store.pending(account: account).isEmpty }
        XCTAssertEqual(sent, [], "finished elsewhere since")
    }

    func testHeadphonesThatLeaveDuringACallStayQuiet() async throws {
        serverBook = bookJSON(5, secondsAgo: 600)
        for leaves in [false, true] {
            await player.play(audiobook: try book(serverBook!), startPosition: 5)
            beginCall()
            if leaves { disconnectHeadphones() }
            endCall()
            XCTAssertEqual(player.isPlaying, !leaves)
        }
    }

    func testPausedDuringACallStaysPaused() async throws {
        serverBook = bookJSON(5, secondsAgo: 600)
        await player.play(audiobook: try book(serverBook!), startPosition: 5)
        beginCall()
        player.pause()
        endCall()
        XCTAssertFalse(player.isPlaying)
    }

    /// At an hour in a ten hour book, and the server has `position`.
    private func longBook(_ position: Int) -> String {
        bookJSON(position, secondsAgo: -60).replacingOccurrences(of: #""duration":60"#, with: #""duration":36000"#)
    }

    func testListeningWithoutASignalCountsOverGoingBackElsewhere() async throws {
        try await loadPaused()
        player.trustedPause = 0
        serverBook = nil
        player.skipForward(seconds: 30)
        try await wait("the queue") { store.pending(account: account)[bookId] == 3630 }

        player.isPlaying = true
        player.position = 3900
        serverBook = longBook(1200)
        player.pause()
        try await wait("the place") { sent.last == "3900 0 false" }
        try await settle()
        XCTAssertEqual(player.position, 3900)
        XCTAssertEqual(store.pending(account: account), [:])
    }

    func testAPlaceThatIsHeldBackStaysInTheQueue() async throws {
        try await loadPaused()
        player.trustedPause = 0
        serverBook = nil
        player.skipForward(seconds: 30)
        try await wait("the queue") { store.pending(account: account)[bookId] == 3630 }

        // Further elsewhere: not overwritten while they listen here.
        player.isPlaying = true
        player.position = 3900
        serverBook = longBook(9000)
        NetworkMonitor.shared.onReturn?()
        try await settle()
        XCTAssertEqual(store.pending(account: account), [bookId: 3630])
        XCTAssertEqual(player.position, 3900)
        player.pause()
        try await wait("the further place") { player.position == 9000 }
        XCTAssertEqual(sent, [])
        XCTAssertEqual(store.pending(account: account), [:])
    }

    func testALateAnswerDoesNotMoveSomebodyWhoListenedOn() async throws {
        try await loadPaused()
        player.trustedPause = 0
        serverBook = longBook(9000)
        MockURLProtocol.delay = { _ in 0.5 }
        player.skipForward(seconds: 30)
        try await Task.sleep(for: .milliseconds(100))
        player.isPlaying = true
        player.position = 3700
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(player.position, 3700)
        XCTAssertEqual(sent, [], "nor is the place there overwritten")
        XCTAssertEqual(store.pending(account: account), [bookId: 3630], "and the one here waits")
    }

    func testAPlaceWaitsWhenTheServerDoesNotAnswer() async throws {
        try await loadPaused()
        player.trustedPause = 0
        player.answerDeadline = 0.3
        MockURLProtocol.delay = { _ in 30 }
        player.skipForward(seconds: 30)
        try await wait("the queue") { store.pending(account: account)[bookId] == 3630 }
    }

    func testAPlaceFromBeforeTheAppWasKilledIsSentAtTheStart() async throws {
        store.serverHas(20, account: account, audiobookId: bookId)
        store.saveLocal(account: account, audiobookId: bookId, position: 30)
        store.serverHas(50, account: account, audiobookId: 7)
        store.saveLocal(account: account, audiobookId: 7, position: 50)
        serverBook = bookJSON(20, secondsAgo: 600)
        await player.restoreLastPlayed()
        try await wait("the place") { !sent.isEmpty }
        try await settle()
        XCTAssertEqual(sent, ["30 0 false"])
        XCTAssertFalse(store.isUnsent(account: account, audiobookId: bookId))
        XCTAssertNil(MockURLProtocol.capturedRequests.first { $0.url!.path.hasSuffix("audiobooks/7") }, "the server has that one")
    }

    private final class SlowSeeks: AVPlayer {
        override func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime, completionHandler: @escaping (Bool) -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { completionHandler(true) }
        }
    }

    func testAnAnswerDuringASkipLooksAtWhereItGoes() async throws {
        try await loadPaused()
        player.trustedPause = 0
        player.player = SlowSeeks()
        serverBook = longBook(9000)
        player.skipForward(seconds: 30)
        player.isPlaying = true
        try await Task.sleep(for: .milliseconds(50))
        NetworkMonitor.shared.onReturn?()
        try await wait("the other place") { player.position == 9000 }
    }

    func testARefusedPlaceIsNotTriedWithEverySave() async throws {
        try await loadPaused()
        store.savePending(account: account, audiobookId: 7, position: 1200)
        let answers = MockURLProtocol.requestHandler!
        MockURLProtocol.requestHandler = { request in
            guard request.url!.path.hasSuffix("audiobooks/7") else { return try answers(request) }
            return (HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }
        for place in [3700.0, 3800, 3900] {
            await player.seek(to: place)
            try await settle()
        }
        XCTAssertEqual(sent.count, 3)
        XCTAssertEqual(MockURLProtocol.capturedRequests.filter { $0.url!.path.hasSuffix("audiobooks/7") }.count, 1)
        XCTAssertEqual(store.pending(account: account), [7: 1200], "it is kept")
    }

    func testClearingDoesNotWaitLongForAPlaceOnItsWay() async throws {
        try await loadPaused()
        player.sendDeadline = 0.5
        MockURLProtocol.delay = { $0.httpMethod == "POST" ? 6 : 0 }
        await player.seek(to: 3700)
        try await settle()
        let start = Date()
        try await player.clearProgress(audiobookId: bookId)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertEqual(store.pending(account: account), [:])
        XCTAssertNil(try book(serverBook!).progress)
    }

    func testASkipInANewBookBeforeTheFirstAnswerIsKept() async throws {
        serverBook = nil
        await player.play(audiobook: try book(clearedBook))
        player.skipForward(seconds: 30)
        try await wait("the skip") { player.position >= 30 }
        player.pause()
        try await wait("the queue") { store.pending(account: account)[bookId] != nil }
        sent = []

        serverBook = clearedBook
        NetworkMonitor.shared.onReturn?()
        try await wait("the place") { !sent.isEmpty }
        try await settle()
        XCTAssertGreaterThanOrEqual(player.position, 30)
        XCTAssertEqual(sent.first?.hasPrefix("3"), true, "\(sent)")
    }

    /// The restore and the queue both ask for the book: either may hear first.
    /// The question with the number `late` is answered last.
    private func relaunch(late: Int) {
        player.stop(syncProgress: false)
        player = AudioPlayerService()
        player.configure(api: api)
        UserDefaults.standard.set(bookId, forKey: "lastPlayedAudiobookId")
        let asked = OSAllocatedUnfairLock(initialState: 0)
        MockURLProtocol.delay = { [bookId] request in
            guard request.url!.path.hasSuffix("audiobooks/\(bookId)") else { return 0 }
            let number = asked.withLock { $0 += 1; return $0 }
            return number == late ? 0.5 : 0
        }
    }

    func testTheLastBitOfListeningGivesWayToAnotherDevice() async throws {
        for late in 1...2 {
            relaunch(late: late)
            store.serverHas(1000, account: account, audiobookId: bookId)
            store.saveLocal(account: account, audiobookId: bookId, position: 1017)
            serverBook = longBook(900)
            await player.restoreLastPlayed()
            try await Task.sleep(for: .seconds(1))
            XCTAssertEqual(store.pending(account: account), [:])
            XCTAssertEqual(sent, [])
            XCTAssertEqual(player.position, 900)
            XCTAssertEqual(store.localProgress(account: account, audiobookId: bookId)?.position, 900)
        }
    }

    func testAWaitingFinishSurvivesTheRestore() async throws {
        for late in 1...2 {
            relaunch(late: late)
            sent = []
            // The place at the end got there, but its answer did not arrive.
            store.serverHas(3600, account: account, audiobookId: bookId)
            store.saveLocal(account: account, audiobookId: bookId, position: 0)
            store.savePendingFinish(account: account, audiobookId: bookId)
            serverBook = longBook(35_999)
            await player.restoreLastPlayed()
            try await Task.sleep(for: .seconds(1))
            XCTAssertEqual(sent, ["0 1 false"])
            XCTAssertEqual(player.position, 0)
            XCTAssertEqual(store.pending(account: account), [:])
        }
    }

    func testAPlacePickedWhileTheQueueAsksIsKept() async throws {
        try await loadPaused()
        store.saveLocal(account: account, audiobookId: bookId, position: 3617)
        store.queueUnsent(account: account)
        serverBook = longBook(900)
        MockURLProtocol.delay = { $0.httpMethod == "GET" ? 0.5 : 0 }
        player.syncPendingProgress()
        try await Task.sleep(for: .milliseconds(100))
        await player.seek(to: 5000)
        try await wait("the place") { !sent.isEmpty }
        try await settle()
        XCTAssertEqual(sent, ["5000 0 false"])
        XCTAssertEqual(player.position, 5000)
    }
}
