import Foundation

/// The words VoiceOver says for books, times and states. The screens show
/// short forms ("1h 5m", "1.5x", "35%"), which are read out badly or not at
/// all; these are the same facts in full words.
enum SpokenText {
    // MARK: - Times

    /// "1 hour 5 minutes", "12 hours", "40 seconds". Seconds are only said
    /// below one minute.
    static func duration(_ seconds: Int) -> String {
        let total = max(0, seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if total < 60 { return count(total, "second") }
        return [
            hours > 0 ? count(hours, "hour") : nil,
            minutes > 0 ? count(minutes, "minute") : nil,
        ].compactMap { $0 }.joined(separator: " ")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        duration(wholeSeconds(seconds))
    }

    /// "1 minute 15 seconds": for places in short chapters.
    static func exactDuration(_ seconds: Int) -> String {
        let total = max(0, seconds)
        let rest = total % 60
        if total < 60 || rest == 0 { return duration(total) }
        return duration(total - rest) + " " + count(rest, "second")
    }

    static func count(_ number: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(number) \(number == 1 ? singular : plural ?? singular + "s")"
    }

    // MARK: - Playback position

    /// Below this length a position is told in steps of 15 seconds instead of
    /// whole minutes.
    private static let shortDuration: TimeInterval = 600

    /// "1 hour 5 minutes of 12 hours". It changes once a minute (every 15
    /// seconds in a short chapter) and not every second, so VoiceOver does not
    /// keep talking over the book.
    static func position(_ position: TimeInterval, of duration: TimeInterval) -> String {
        let total = wholeSeconds(duration)
        guard total > 0 else {
            // The length is not known yet.
            let minutes = wholeSeconds(position) / 60
            return minutes == 0 ? "Not started" : self.duration(minutes * 60)
        }
        let current = min(wholeSeconds(position), total)
        if duration < shortDuration {
            return "\(exactDuration(current / 15 * 15)) of \(exactDuration(total))"
        }
        let minutes = current / 60
        let spoken = minutes == 0 ? count(0, "minute") : self.duration(minutes * 60)
        return "\(spoken) of \(self.duration(total))"
    }

    /// How far one swipe up or down moves the position: always enough to be
    /// heard in `position(_:of:)`.
    static func seekStep(duration: TimeInterval) -> TimeInterval {
        switch duration {
        case ..<shortDuration: 15
        case ..<7200: 60
        default: 300
        }
    }

    /// Where the position lands after one swipe, inside the book or chapter.
    /// Nil while the length is unknown: there is nowhere sensible to go.
    static func seekTarget(from position: TimeInterval, duration: TimeInterval, forward: Bool) -> TimeInterval? {
        guard duration.isFinite, duration > 0, position.isFinite else { return nil }
        let step = seekStep(duration: duration)
        // The very end would finish the book or leave the chapter.
        let last = max(0, duration - 1)
        return min(last, max(0, position + (forward ? step : -step)))
    }

    // MARK: - Player

    /// 1.25 → "1.25 times", 1 → "Normal".
    static func speed(_ speed: Float) -> String {
        let number = PlaybackSpeeds.number(speed)
        return number == "1" ? "Normal" : "\(number) times"
    }

    static func sleepTimer(remaining: TimeInterval?, atEndOfChapter: Bool) -> String {
        if atEndOfChapter { return "At the end of the chapter" }
        guard let remaining, remaining > 0 else { return "Off" }
        if remaining < 60 { return "Less than a minute left" }
        return "\(duration(wholeSeconds(remaining) / 60 * 60)) left"
    }

    static func nowPlaying(title: String, author: String?) -> String {
        "Now playing: \(byline(title: title, author: author))"
    }

    /// The mini player's second part: what it does, and the chapter.
    static func playbackState(isPlaying: Bool, isBuffering: Bool = false, chapter: String? = nil) -> String {
        let state = isPlaying ? (isBuffering ? "Buffering" : "Playing") : "Paused"
        return join([state, chapter])
    }

    static func chapter(title: String, duration: TimeInterval?) -> String {
        join([title, duration.map { self.duration($0) }])
    }

    /// One line of the listening history.
    static func session(date: String, start: Int, end: Int?, chapter: String?) -> String {
        let from = duration(start)
        let range = end.map { "from \(from) to \(duration($0)), \(duration(max(0, $0 - start)))" }
            ?? "from \(from), in progress"
        return join([date, range, chapter])
    }

    // MARK: - Books

    /// "35% listened, 4 hours left", "Completed", or nil for a book that was
    /// not started.
    static func progress(position: Int, duration: Int?, completed: Bool) -> String? {
        if completed { return "Completed" }
        guard position > 0 else { return nil }
        guard let duration, duration > 0 else { return "Started" }
        let percent = min(100, position * 100 / duration)
        let listened = percent == 0 ? "Less than 1% listened" : "\(percent)% listened"
        let left = duration - position
        return left > 0 ? "\(listened), \(self.duration(left)) left" : listened
    }

    static func progress(of book: Audiobook) -> String? {
        guard let progress = book.progress else { return nil }
        return self.progress(position: progress.position, duration: book.duration, completed: progress.completed == 1)
    }

    static func byline(title: String, author: String?) -> String {
        guard let author, !author.isEmpty else { return title }
        return "\(title), by \(author)"
    }

    /// What else a row shows about a book, besides title, author and progress.
    enum BookDetail {
        case seriesPosition, series, narrator, duration, rating, downloaded
    }

    /// A card or row as one sentence: title, author, progress, then the rest.
    static func book(_ book: Audiobook, details: [BookDetail] = [], leading: String? = nil, inReadingList: Bool = false) -> String {
        let progress = progress(of: book)
        var parts: [String?] = [leading, byline(title: book.title, author: book.author), progress]
        for detail in details {
            switch detail {
            case .seriesPosition: parts.append(book.seriesPosition.map { "Book \(seriesNumber($0))" })
            case .series: parts.append(book.series)
            case .narrator: parts.append(book.narrator.map { "Narrated by \($0)" })
            case .duration: parts.append(book.duration.map { "\(self.duration($0)) long" })
            case .rating: parts.append(book.userRating.map { rating(Double($0)) })
            case .downloaded: parts.append("Downloaded")
            }
        }
        // Not said on the reading list itself.
        if book.isQueued == true && !inReadingList { parts.append("In reading list") }
        if let source = book.source {
            parts.append("From \(source.name)'s library")
            // A download plays without the other server.
            if !book.isAvailable && !details.contains(.downloaded) { parts.append("Offline") }
        }
        return join(parts)
    }

    static func seriesNumber(_ position: Float) -> String {
        Double(position).formatted(.number.precision(.fractionLength(0...1)).grouping(.never).locale(english))
    }

    /// "4.5 stars"
    static func rating(_ stars: Double) -> String {
        let text = stars.formatted(.number.precision(.fractionLength(0...1)).locale(english))
        return "\(text) \(text == "1" ? "star" : "stars")"
    }

    // MARK: - Groups of books

    static func series(_ series: SeriesInfo, authors: [String], completed: Int) -> String {
        join([
            series.series,
            authors.isEmpty ? nil : "by \(authors.joined(separator: " and "))",
            count(series.bookCount, "book"),
            completed > 0 ? "\(completed) completed" : nil,
            series.averageRating.map { rating(Double($0)) },
        ])
    }

    static func author(_ author: AuthorInfo, series: [String], totalDuration: Int, completed: Int) -> String {
        join([
            author.author,
            count(author.bookCount, "book"),
            totalDuration >= 3600 ? count(totalDuration / 3600, "hour") : nil,
            completed > 0 ? "\(completed) completed" : nil,
            series.isEmpty ? nil : "Series: \(series.joined(separator: ", "))",
        ])
    }

    static func collection(_ collection: Collection) -> String {
        join([
            collection.name,
            count(collection.bookCount ?? 0, "book"),
            collection.isPublic == 1 ? "Public" : nil,
            collection.isOwner != 1 ? collection.creatorUsername.map { "Made by \($0)" } : nil,
            collection.description,
        ])
    }

    static func wishlist(_ wishlist: Wishlist) -> String {
        join([
            wishlist.name,
            wishlist.name.caseInsensitiveCompare("Wishlist") == .orderedSame ? nil : "Wishlist",
            wishlist.isPublic ? "Public" : "Private",
            count(wishlist.items.count, "line"),
        ])
    }

    // MARK: - Downloads

    /// The download button: what a tap does now, and how the download stands.
    static func download(_ state: DownloadState) -> (label: String, value: String) {
        switch state {
        case .notDownloaded:
            return ("Download", "")
        case .downloading(let progress):
            // Negative progress = size unknown. In steps of 10%, so that it is
            // not read out all the time.
            let percent = Int(min(1, progress) * 10) * 10
            return ("Cancel download", progress >= 0 ? "Downloading, \(percent)%" : "Downloading")
        case .downloaded:
            return ("Downloaded", "")
        case .failed:
            return ("Retry download", "Download failed")
        }
    }

    // MARK: - Dates

    /// "5 minutes ago", or nil when it is a week or longer and a date is better.
    static func ago(_ interval: TimeInterval) -> String? {
        switch interval {
        case ..<60: "Just now"
        case ..<3600: "\(count(Int(interval / 60), "minute")) ago"
        case ..<86400: "\(count(Int(interval / 3600), "hour")) ago"
        case ..<604_800: "\(count(Int(interval / 86400), "day")) ago"
        default: nil
        }
    }

    // MARK: - Search

    static func searchResults(books: Int, series: Int, authors: Int) -> String {
        let found = [
            books > 0 ? count(books, "book") : nil,
            series > 0 ? count(series, "series", "series") : nil,
            authors > 0 ? count(authors, "author") : nil,
        ].compactMap { $0 }
        return found.isEmpty ? "No results" : "Found \(found.joined(separator: ", "))"
    }

    // MARK: - Helpers

    /// The app's texts are English on every phone, so its numbers are too.
    private static let english = Locale(identifier: "en_US")

    static func join(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// A stream's position and duration can be NaN or infinite for a moment.
    private static func wholeSeconds(_ seconds: TimeInterval) -> Int {
        seconds.isFinite ? Int(max(0, min(seconds, 1e9))) : 0
    }
}

/// The speeds offered as buttons, and as steps for VoiceOver.
enum PlaybackSpeeds {
    static let presets: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    /// "1.25x", as the player shows it.
    static func label(_ speed: Float) -> String { "\(number(speed))x" }

    /// "1.25", "1.5", "2": all decimals a speed has, and no more.
    static func number(_ speed: Float) -> String {
        ((Double(speed) * 100).rounded() / 100)
            .formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US")))
    }

    /// The next preset up or down, or nil at either end.
    static func next(after speed: Float, faster: Bool) -> Float? {
        faster
            ? presets.first { $0 > speed + 0.01 }
            : presets.last { $0 < speed - 0.01 }
    }
}
