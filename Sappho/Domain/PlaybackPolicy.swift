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
    /// listened to the book on another device since keeps theirs, and a book
    /// finished there in the meantime is finished already. A place at the end of
    /// the book is this listener's own, whatever the clocks say.
    static func shouldSend(finishedAt: Date, server: Progress?, knownDuration: TimeInterval?) -> Bool {
        guard let server, let serverDate = ProgressReconciler.parseServerTimestamp(server.updatedAt),
              serverDate > finishedAt else { return true }
        if server.isCompleted { return false }
        return server.position == 0
            || PlaybackCompletionPolicy.isGenuineEnd(position: TimeInterval(server.position), knownDuration: knownDuration)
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

enum PlaceRecordPolicy {
    /// A bigger move than this while paused is a place somebody picked (a
    /// chapter, the position bar) and not a tap or two on skip.
    static let pickedPlace = 120

    /// Whether the place is worth saving and sending. A paused player has
    /// nothing to say: its place was sent when it was paused, and since then
    /// the listener may have gone on with the book on another device.
    static func isNews(wasListening: Bool, position: Int, recorded: Int) -> Bool {
        wasListening || abs(position - recorded) > pickedPlace
    }

    /// How long a pause has to be before the server is asked for a newer place.
    static let trustedPause: TimeInterval = 30

    /// `pausedFor` is nil for a book that was loaded without being played.
    static func shouldAskServer(pausedFor: TimeInterval?, trustedPause: TimeInterval = trustedPause) -> Bool {
        pausedFor.map { $0 > trustedPause } ?? true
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

// MARK: - Audio session events

enum InterruptionPolicy {
    /// Resume after an interruption (phone call, Siri, alarm) only if the
    /// system says resuming is appropriate AND we were playing when it began.
    /// Either alone is wrong: a paused book must not start by itself after a
    /// call, and another app taking over audio must not be undone.
    static func shouldResume(systemSaysShouldResume: Bool, wasPlaying: Bool) -> Bool {
        systemSaysShouldResume && wasPlaying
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

enum LateProgressPolicy {
    /// Playback starts at once from what the device knows; the server's copy
    /// of the book arrives afterwards. Move to the server's position only if
    /// it is genuinely different (listened on another device) and the listener
    /// has barely started -- never yank someone who is already listening.
    static let minimumJump: TimeInterval = 5
    static let graceListening: TimeInterval = 30

    static func seekTarget(startedAt: TimeInterval, currentPosition: TimeInterval, resolvedServerPosition: Int) -> TimeInterval? {
        let target = TimeInterval(resolvedServerPosition)
        guard abs(target - startedAt) > minimumJump else { return nil }
        guard currentPosition - startedAt <= graceListening else { return nil }
        return target
    }

    /// Whether playback went on from a place the server agrees with.
    static func agrees(startedAt: TimeInterval, resolvedServerPosition: Int) -> Bool {
        abs(TimeInterval(resolvedServerPosition) - startedAt) <= minimumJump
    }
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
