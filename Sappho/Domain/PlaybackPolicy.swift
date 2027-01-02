import AVFAudio
import Foundation

// Pure decision rules pulled out of the services so they can be unit tested
// without a player, a network or a device. Each one encodes a bug that shipped:
// keep the rule here and the side effects in the service.

// MARK: - Auth

enum AuthFailurePolicy {
    /// Whether an HTTP status from an authenticated request means the session
    /// is gone and the stored tokens should be cleared.
    ///
    /// - 401 means the token is missing, expired or revoked. Clear it, unless
    ///   the request was already retried with a freshly refreshed token: a
    ///   brand-new token cannot be expired, so a 401 then is the endpoint's own
    ///   answer (e.g. "Current password is incorrect"), not a dead session.
    /// - 403 means the token is valid but this request is forbidden by policy
    ///   (admin-only route, must_change_password, SSO account). The server
    ///   documents that clients must NOT log out on it (server/auth.js).
    static func shouldClearSession(statusCode: Int, retriedWithFreshToken: Bool) -> Bool {
        statusCode == 401 && !retriedWithFreshToken
    }

    /// Whether the answer to a token refresh is the server's definite no. Every
    /// other failure (no connection, 5xx, 429, a page from a proxy or from the
    /// network's sign-in) says nothing about the session, which then stays.
    static func isRefreshRefused(statusCode: Int, body: Data) -> Bool {
        (statusCode == 401 || statusCode == 403) && isFromServer(body)
    }

    /// The server gives its reason as JSON: `{"error": "..."}`.
    static func isFromServer(_ body: Data) -> Bool {
        let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        return object?["error"] is String
    }

    /// True when a 403 body is the server's "change your password first" gate.
    static func isPasswordChangeRequired(statusCode: Int, body: Data) -> Bool {
        guard statusCode == 403,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return false
        }
        if let flag = object["must_change_password"] as? Bool { return flag }
        if let flag = object["must_change_password"] as? Int { return flag == 1 }
        return false
    }
}

// MARK: - Finishing a book

enum PlaybackCompletionPolicy {
    /// How close to the book's real end playback must be for "the file ended"
    /// to count as "the book is finished".
    static let finishTolerance: TimeInterval = 60

    /// The book's length as the server knows it: its duration, or failing
    /// that the end of the last chapter. Never the player item's own duration,
    /// because a truncated file or a part-1 stream reports its own short length.
    static func knownDuration(bookDuration: Int?, chapters: [Chapter]?) -> TimeInterval? {
        if let bookDuration, bookDuration > 0 {
            return TimeInterval(bookDuration)
        }
        if let last = chapters?.max(by: { $0.startTime < $1.startTime }),
           let length = last.duration, length > 0 {
            return last.startTime + length
        }
        return nil
    }

    /// True only when the end of the audio is genuinely the end of the book.
    /// An early end (multi-file part 1, truncated download) must not mark the
    /// book finished and reset it to 0.
    static func isGenuineEnd(position: TimeInterval, knownDuration: TimeInterval?) -> Bool {
        guard let knownDuration, knownDuration > 0 else { return false }
        return position >= knownDuration - finishTolerance
    }
}

/// A finish that waits for the server.
enum PendingFinishPolicy {
    /// Finishing moves the server's place to the start. Somebody who has
    /// listened to the book on another device since keeps theirs. `known` is
    /// the place the server was known to have. A place at the end of the book is
    /// this listener's own, sent just before.
    static func shouldSend(known: Int?, server: Progress?, knownDuration: TimeInterval?) -> Bool {
        guard let server, server.position > 0 else { return true }
        if let known, PlacePolicy.isSame(known, server.position) { return true }
        return PlaybackCompletionPolicy.isGenuineEnd(position: TimeInterval(server.position), knownDuration: knownDuration)
    }
}

/// "Clear Progress" or "Not Finished" that waits for the server.
struct PendingReset: Equatable {
    enum Kind: String, Codable { case clear, notFinished }
    let kind: Kind
    let askedAt: Date
    /// Every place that came from this device or was seen on it. One of them
    /// may have reached the server without an answer.
    var ours: [Int] = []

    /// Somebody who has gone on with the book on another device since keeps
    /// what they have there.
    func shouldSend(server: Progress?) -> Bool {
        guard let server else { return false }
        switch kind {
        case .clear:
            return ours.contains { PlacePolicy.isSame($0, server.position) }
        case .notFinished:
            guard server.isCompleted else { return false }
            // Finished since, by more than two clocks can differ.
            return ProgressReconciler.parseServerTimestamp(server.updatedAt).map { $0 <= askedAt.addingTimeInterval(60) } ?? true
        }
    }
}

// MARK: - Where a seek lands

enum PositionMath {
    /// The book's length: the server's, or the player item's when the server
    /// has none. 0 while neither is known (a stream says "indefinite" first).
    static func bookLength(stored: Int?, item: TimeInterval?) -> TimeInterval {
        if let stored, stored > 0 { return TimeInterval(stored) }
        if let item, item.isFinite, item > 0 { return item }
        return 0
    }

    /// The length the position bar covers: the chapter's, or the book's with no
    /// chapter. A chapter without a length runs to the end of the book. Nil
    /// while unknown: the bar then stays put, since any place on it is a guess.
    static func barLength(chapter: Chapter?, bookLength: TimeInterval) -> TimeInterval? {
        if let length = chapter?.duration, length.isFinite, length > 0 { return length }
        let length = bookLength - (chapter?.startTime ?? 0)
        return bookLength > 0 && length.isFinite && length > 0 ? length : nil
    }

    /// How much of the bar is filled, 0...1.
    static func fraction(elapsed: TimeInterval, length: TimeInterval?) -> Double {
        guard let length, length > 0 else { return 0 }
        return max(0, min(1, elapsed / length))
    }

    /// The place in the book for `elapsed` seconds on a bar that starts at
    /// `start`. Nil (no seek) while the length is unknown.
    static func seekTarget(elapsed: TimeInterval, start: TimeInterval, length: TimeInterval?) -> TimeInterval? {
        guard let length, length > 0, elapsed.isFinite else { return nil }
        return start + max(0, min(length, elapsed))
    }

    /// The same for a place on the bar, 0...1.
    static func seekTarget(fraction: Double, start: TimeInterval, length: TimeInterval?) -> TimeInterval? {
        seekTarget(elapsed: fraction * (length ?? 0), start: start, length: length)
    }

    /// Skipping forward never goes back, whatever is known about the length.
    static func skipForwardTarget(from position: TimeInterval, seconds: TimeInterval, bookLength: TimeInterval) -> TimeInterval {
        guard bookLength > 0 else { return position + seconds }
        return max(position, min(position + seconds, bookLength))
    }
}

// MARK: - Which position wins

/// A position saved on this device, with when it was saved.
struct LocalProgress: Codable, Equatable {
    let position: Int
    let updatedAt: Date
}

enum ProgressReconciler {
    /// Pick the position to start from: the newer of the server's and this
    /// device's, by timestamp. With no usable server timestamp, the further
    /// position wins (losing listening is worse than replaying a little).
    ///
    /// `untimedLocal` is a position saved before timestamps were recorded
    /// (the pre-1.0.1 "last played" slot); with no way to order it, the
    /// further position wins.
    static func resolve(serverPosition: Int?, serverUpdatedAt: String?, local: LocalProgress?, untimedLocal: Int? = nil) -> Int {
        let server = serverPosition ?? 0
        guard let local else { return max(server, untimedLocal ?? 0) }
        guard serverPosition != nil else { return local.position }
        guard let serverDate = parseServerTimestamp(serverUpdatedAt) else {
            return max(server, local.position)
        }
        return local.updatedAt > serverDate ? local.position : server
    }

    /// The server stores SQLite `CURRENT_TIMESTAMP`, "YYYY-MM-DD HH:MM:SS" in
    /// UTC; accept ISO 8601 too in case a route formats it.
    static func parseServerTimestamp(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let sqlite = DateFormatter()
        sqlite.locale = Locale(identifier: "en_US_POSIX")
        sqlite.timeZone = TimeZone(identifier: "UTC")
        sqlite.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let date = sqlite.date(from: value) { return date }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: value) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: value)
    }
}

/// What this device knows about a book's place before the server is asked.
struct PlaceClaim: Equatable {
    /// The place on this device.
    var here: Int?
    /// Whether the server has not been told about `here`.
    var isUnsent = false
    /// What the server was last known to have.
    var known: Int?
    /// What waits in the queue. It may have arrived without an answer.
    var pending: Int?

    /// Finding one of these on the server says nothing about another device.
    var ours: [Int] { [here, known, pending].compactMap { $0 } }
}

enum PlaceAnswer: Equatable {
    /// This is the place, and the server may have it.
    case stay
    /// The listener went on with the book elsewhere.
    case move(Int)
    /// So they did, and further, but they are listening here by now: the place
    /// there stays until it has been passed, or they pause.
    case wait
}

/// Where a book is when it may have gone on on another device. That has happened
/// only when the server has another place than the one it was known to have: no
/// clocks are compared.
enum PlacePolicy {
    /// How long a pause has to be before the server is asked for a newer place.
    static let trustedPause: TimeInterval = 30
    /// Who has listened for longer than this is not moved any more.
    static let moment: TimeInterval = 15
    /// Playing, this device's place is this much ahead of the last one sent.
    static let unsentListening = 30
    /// The server ignores places before this.
    static let firstSavedPlace = 5

    static func isSame(_ a: Int, _ b: Int) -> Bool { abs(a - b) <= 2 }

    /// The place to go on from. No progress on the server is place 0.
    static func place(_ claim: PlaceClaim, server: Progress?, knownDuration: TimeInterval?) -> Int {
        let serverPlace = server?.position ?? 0
        guard let here = claim.here else { return serverPlace }
        if claim.ours.contains(where: { isSame($0, serverPlace) }) { return here }
        // From a version that did not remember what the server had.
        if claim.known == nil, server != nil, (0...unsentListening).contains(here - serverPlace) { return here }
        // Finished elsewhere since. Nothing is further than that.
        if let server, server.isCompleted, claim.known != nil,
           serverPlace == 0 || PlaybackCompletionPolicy.isGenuineEnd(position: TimeInterval(serverPlace), knownDuration: knownDuration) {
            return 0
        }
        // Listened to on both: the further place. Otherwise the other device's,
        // also when it went back in the book or cleared it.
        return claim.isUnsent ? max(here, serverPlace) : serverPlace
    }

    /// What to do when the server has answered. `startedAt` is where the
    /// listener set off, `position` where they are now. After more than a moment
    /// theirs is the latest listening: they are never moved back, and forward
    /// not before they pause.
    static func answer(
        _ claim: PlaceClaim, startedAt: Int?, position: Int, isPaused: Bool, server: Progress?, knownDuration: TimeInterval?
    ) -> PlaceAnswer {
        // A new book: nothing there to go to.
        if claim.here == nil, server.map({ $0.position == 0 && !$0.isCompleted }) ?? true { return .stay }
        let target = ReplayPolicy.startPosition(
            place(claim, server: server, knownDuration: knownDuration),
            completed: server?.isCompleted == true,
            knownDuration: knownDuration
        )
        if let startedAt, isSame(target, startedAt) { return .stay }
        if let here = claim.here, isSame(target, here) { return .stay }
        let hasListened = startedAt.map { TimeInterval(abs(position - $0)) > moment } ?? true
        if hasListened, target <= position { return .stay }
        return hasListened && !isPaused ? .wait : .move(target)
    }
}

enum ReplayPolicy {
    /// Playing a finished book again starts at its beginning: the place may
    /// still be its end, where there is nothing left to hear.
    static func startPosition(_ position: Int, completed: Bool, knownDuration: TimeInterval?) -> Int {
        let atEnd = PlaybackCompletionPolicy.isGenuineEnd(position: TimeInterval(position), knownDuration: knownDuration)
        return completed && atEnd ? 0 : position
    }
}

// MARK: - Chapters

enum ChapterPolicy {
    /// The chapter at a place. A seek to a chapter's start can land a hair
    /// before it, which must not count as the chapter before.
    static func chapter(at position: TimeInterval, in chapters: [Chapter]) -> Chapter? {
        chapters.last { position + 0.1 >= $0.startTime }
    }

    /// Whether playback (not a seek) has come to the end of `previous`.
    static func hasEnded(_ previous: Chapter?, now: Chapter?) -> Bool {
        guard let previous, let now else { return false }
        return now.startTime > previous.startTime
    }
}

// MARK: - Audio session events

enum InterruptionPolicy {
    /// Resume after an interruption (phone call, Siri, alarm) only if the
    /// system says resuming is appropriate AND we were playing when it began.
    /// Either alone is wrong: a paused book must not start by itself after a
    /// call, and another app taking over audio must not be undone.
    static func shouldResume(systemSaysShouldResume: Bool, wasPlaying: Bool) -> Bool {
        systemSaysShouldResume && wasPlaying
    }

    /// Headphones or a car that leave during a call: what played on them must
    /// not go on from the phone's speaker afterwards. (A headset that only
    /// switches over to the call is still there.)
    static func staysPaused(afterDisconnect outputs: [AVAudioSession.Port]) -> Bool {
        outputs.allSatisfy { $0 == .builtInSpeaker || $0 == .builtInReceiver }
    }
}

enum PlayRequestPolicy {
    /// "Play" on the book that is already loaded continues from where the
    /// player is, instead of reloading it at the position the caller fetched
    /// (which may be an hour stale). An explicit start (a chapter tap) still
    /// restarts at that position.
    static func shouldResumeLoadedBook(loadedBookId: Int?, requestedBookId: Int, explicitStart: TimeInterval?) -> Bool {
        explicitStart == nil && loadedBookId == requestedBookId
    }
}

// MARK: - Starting on a slow link

enum StreamStartPolicy {
    /// How to start the player item.
    ///
    /// A downloaded file starts with a plain play(). A stream starts with
    /// playImmediately(atRate:): with the default
    /// `automaticallyWaitsToMinimizeStalling`, AVPlayer holds a stream until
    /// it predicts it can play to the end without stalling, which on a slow
    /// cellular link can mean a long silent wait for an audiobook. Playing
    /// as soon as there is audio, and leaving the auto-wait on so it recovers
    /// by itself after a stall, is the better trade for speech.
    ///
    /// The forward buffer is left to the system (0): for a progressive
    /// download it already buffers ahead generously, which is what gets a car
    /// through a dead spot; capping it would only make stalls more likely.
    static func startImmediately(isLocalFile: Bool) -> Bool {
        !isLocalFile
    }

    static let preferredForwardBufferDuration: TimeInterval = 0
}

enum CarPlayPlaybackPlan {
    /// The copy of the book to start from a CarPlay tap: the tapped row,
    /// with the downloaded copy's chapters when the row has none, so chapter
    /// buttons work offline without a chapters request.
    static func bookToPlay(tapped: Audiobook, downloaded: Audiobook?) -> Audiobook {
        guard let downloaded, downloaded.id == tapped.id,
              tapped.chapters?.isEmpty ?? true,
              let chapters = downloaded.chapters, !chapters.isEmpty else { return tapped }
        return tapped.withChapters(chapters)
    }
}

// MARK: - Now Playing text

enum ChapterProgressSetting {
    static let key = "showChapterProgress"

    /// Whether the scrubber covers the current chapter rather than the book.
    /// The app's toggles default it to true (@AppStorage); reading it with
    /// `bool(forKey:)` gave false until the toggle was flipped, so the lock
    /// screen and CarPlay used the whole book while the app used the chapter.
    static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

enum NowPlayingText {
    struct Lines: Equatable {
        let title: String
        let artist: String
        let album: String?
    }

    /// The lines CarPlay and the lock screen show. The title is always the
    /// book: with the chapter as the title the car showed "Chapter 12" and not
    /// which book it was. The chapter goes on the second line, after the
    /// author, in the album slot the series used; while audio is loading that
    /// slot says "Buffering…" instead.
    static func lines(
        bookTitle: String,
        author: String?,
        series: String?,
        chapterTitle: String?,
        chapterNumber: Int?,
        chapterCount: Int?,
        waiting: Bool
    ) -> Lines {
        let album: String?
        if waiting {
            album = "Buffering…"
        } else if let chapter = chapterLine(title: chapterTitle, number: chapterNumber, count: chapterCount,
                                            bookTitle: bookTitle) {
            album = chapter
        } else {
            album = series
        }
        return Lines(title: bookTitle, artist: author ?? "Unknown Author", album: album)
    }

    /// "Ch 12 of 40: The Storm". The name is dropped when it only repeats the
    /// number ("Chapter 12", "12") or the book title.
    static func chapterLine(title: String?, number: Int?, count: Int?, bookTitle: String) -> String? {
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isFiller = name.isEmpty || name == bookTitle
            || name.range(of: #"^(chapter|ch\.?|part|track)?\s*\d+$"#, options: [.regularExpression, .caseInsensitive]) != nil
        guard let number else { return isFiller ? nil : name }
        var line = "Ch \(number)"
        if let count, count > 1 { line += " of \(count)" }
        return isFiller ? line : "\(line): \(name)"
    }
}
