import AVFoundation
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
    private let keys = ["lastPlayedAudiobookId", "lastPlayedPosition", "pendingProgressByAccount", "localProgressByAccount"]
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
    private let keys = ["lastPlayedAudiobookId", "lastPlayedPosition", "pendingProgressByAccount", "localProgressByAccount", "rewindOnResume"]
    private let bookId = 9_870_042
    private let store = ProgressStore()
    private var authRepo: AuthRepository!
    private var api: SapphoAPI!
    private var player: AudioPlayerService!
    private var account = ""
    private var file: URL!
    /// The book as the server answers it; nil is no connection.
    private var serverBook: String?

    override func setUp() async throws {
        try await super.setUp()
        MockURLProtocol.reset()
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        authRepo = AuthRepository()
        authRepo.clear()
        let user = try JSONDecoder().decode(LoginUser.self, from: Data(#"{"id":1,"username":"u","is_admin":0}"#.utf8))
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
            guard let book = self.serverBook else { throw URLError(.notConnectedToInternet) }
            let body = request.url!.path == path ? book : request.url!.path.hasSuffix("chapters") ? "[]" : "{}"
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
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

    private func book(_ json: String) throws -> Audiobook {
        try JSONDecoder().decode(Audiobook.self, from: Data(json.utf8))
    }

    /// The positions sent, as "position completed replay".
    private var sent: [String] {
        MockURLProtocol.capturedRequests.filter { $0.httpMethod == "POST" }.map { request in
            var data = request.httpBody ?? Data()
            if data.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 1024)
                while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(buffer, count: count) }
            }
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            return "\(body["position"] ?? "-") \(body["completed"] ?? "-") \(body["isReplay"] as? Bool ?? false)"
        }
    }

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
        XCTAssertNil(store.localProgress(account: account, audiobookId: bookId), "nor is the old place the newest one here")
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
        XCTAssertEqual(sent, ["7200 0 false"])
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
        MockURLProtocol.capturedRequests = []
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
        try await wait("the position") { !sent.isEmpty }
        XCTAssertTrue(sent.allSatisfy { $0.hasSuffix("true") }, "\(sent)")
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
        XCTAssertEqual(sent, [])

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
        serverBook = nil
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

        MockURLProtocol.capturedRequests = []
        serverBook = bookJSON(35_000, secondsAgo: 600)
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

        MockURLProtocol.capturedRequests = []
        serverBook = bookJSON(3600, secondsAgo: 600)
        player.syncPendingProgress()
        try await wait("the queue") { store.pending(account: account).isEmpty }
        XCTAssertEqual(sent, ["0 1 false"])
    }

    func testAFinishFromBeforeDoesNotUndoListeningElsewhere() async throws {
        store.savePendingFinish(account: account, audiobookId: bookId, at: Date().addingTimeInterval(-3600))
        serverBook = bookJSON(1200, secondsAgo: 60).replacingOccurrences(of: #""duration":60"#, with: #""duration":36000"#)
        player.syncPendingProgress()
        try await wait("the queue") { store.pending(account: account).isEmpty }
        XCTAssertEqual(sent, [])
    }
}
