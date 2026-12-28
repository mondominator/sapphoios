import XCTest
@testable import Sappho

/// What VoiceOver says. The numbers here are the ones the screens show.
final class SpokenTextTests: XCTestCase {
    // MARK: - Times

    func testDurationInWords() {
        XCTAssertEqual(SpokenText.duration(0), "0 seconds")
        XCTAssertEqual(SpokenText.duration(1), "1 second")
        XCTAssertEqual(SpokenText.duration(59), "59 seconds")
        XCTAssertEqual(SpokenText.duration(60), "1 minute")
        XCTAssertEqual(SpokenText.duration(119), "1 minute")
        XCTAssertEqual(SpokenText.duration(3600), "1 hour")
        XCTAssertEqual(SpokenText.duration(3900), "1 hour 5 minutes")
        XCTAssertEqual(SpokenText.duration(7260), "2 hours 1 minute")
        XCTAssertEqual(SpokenText.duration(-5), "0 seconds")
    }

    func testExactDurationSaysTheSeconds() {
        XCTAssertEqual(SpokenText.exactDuration(75), "1 minute 15 seconds")
        XCTAssertEqual(SpokenText.exactDuration(120), "2 minutes")
        XCTAssertEqual(SpokenText.exactDuration(45), "45 seconds")
    }

    // MARK: - Position

    func testPositionInWords() {
        XCTAssertEqual(SpokenText.position(3900, of: 43_200), "1 hour 5 minutes of 12 hours")
        XCTAssertEqual(SpokenText.position(0, of: 43_200), "0 minutes of 12 hours")
        XCTAssertEqual(SpokenText.position(99_999, of: 43_200), "12 hours of 12 hours")
    }

    func testPositionBeforeTheDurationIsKnown() {
        XCTAssertEqual(SpokenText.position(0, of: 0), "Not started")
        XCTAssertEqual(SpokenText.position(.nan, of: .nan), "Not started")
        XCTAssertEqual(SpokenText.position(12, of: .infinity), "Not started")
    }

    /// A value that changes every second is read out every second.
    func testPositionStaysTheSameWithinAMinute() {
        let values = Set((3900..<3960).map { SpokenText.position(TimeInterval($0), of: 43_200) })
        XCTAssertEqual(values.count, 1)
    }

    func testShortChapterPositionInStepsOf15Seconds() {
        XCTAssertEqual(SpokenText.position(80, of: 300), "1 minute 15 seconds of 5 minutes")
        XCTAssertEqual(SpokenText.position(89, of: 300), "1 minute 15 seconds of 5 minutes")
        XCTAssertEqual(SpokenText.position(90, of: 300), "1 minute 30 seconds of 5 minutes")
    }

    func testSwipeMovesThePosition() {
        XCTAssertEqual(SpokenText.seekTarget(from: 3900, duration: 43_200, forward: true), 4200)
        XCTAssertEqual(SpokenText.seekTarget(from: 3900, duration: 43_200, forward: false), 3600)
        XCTAssertEqual(SpokenText.seekTarget(from: 600, duration: 1800, forward: true), 660)
        XCTAssertEqual(SpokenText.seekTarget(from: 30, duration: 300, forward: true), 45)
    }

    func testSwipeStaysInsideTheBook() {
        XCTAssertEqual(SpokenText.seekTarget(from: 100, duration: 43_200, forward: false), 0)
        XCTAssertEqual(SpokenText.seekTarget(from: 43_100, duration: 43_200, forward: true), 43_199)
    }

    /// The length is unknown until a stream has started: a swipe must not
    /// throw the listener back to the start.
    func testSwipeDoesNothingWhileTheLengthIsUnknown() {
        for duration: TimeInterval in [0, -20, .nan, .infinity] {
            XCTAssertNil(SpokenText.seekTarget(from: 900, duration: duration, forward: true))
            XCTAssertNil(SpokenText.seekTarget(from: 900, duration: duration, forward: false))
        }
        XCTAssertNil(SpokenText.seekTarget(from: .nan, duration: 1800, forward: true))
        XCTAssertEqual(SpokenText.position(900, of: 0), "15 minutes")
    }

    /// Each swipe has to change what is said, or it seems to do nothing.
    func testEverySwipeIsHeard() {
        for duration: TimeInterval in [300, 1800, 43_200] {
            let next = SpokenText.seekTarget(from: 120, duration: duration, forward: true) ?? 120
            XCTAssertNotEqual(SpokenText.position(120, of: duration), SpokenText.position(next, of: duration))
        }
    }

    // MARK: - Player

    func testSpeedIsShownWithAllItsDecimals() {
        XCTAssertEqual(PlaybackSpeeds.presets.map(PlaybackSpeeds.label),
                       ["0.5x", "0.75x", "1x", "1.25x", "1.5x", "1.75x", "2x", "2.5x", "3x"])
        XCTAssertEqual(PlaybackSpeeds.label(1.1), "1.1x")
        // What adding up steps of 0.1 leads to.
        XCTAssertEqual(PlaybackSpeeds.label(1.3000001), "1.3x")
    }

    func testChapterWithoutTitleIsNamedByItsPlace() {
        let titles: [String?] = ["Prologue", nil, "", "  "]
        let chapters = titles.enumerated().map { index, title in
            Chapter(id: 4711 + index, audiobookId: 1, chapterNumber: index, startTime: Double(index) * 60, duration: 60, title: title)
        }
        XCTAssertEqual(chapters.map(chapters.title), ["Prologue", "Chapter 2", "Chapter 3", "Chapter 4"])
    }

    func testSpeedInWords() {
        XCTAssertEqual(SpokenText.speed(1), "Normal")
        XCTAssertEqual(SpokenText.speed(1.25), "1.25 times")
        XCTAssertEqual(SpokenText.speed(1.5), "1.5 times")
        XCTAssertEqual(SpokenText.speed(2), "2 times")
        XCTAssertEqual(SpokenText.speed(1.1), "1.1 times")
    }

    func testNextSpeed() {
        XCTAssertEqual(PlaybackSpeeds.next(after: 1, faster: true), 1.25)
        XCTAssertEqual(PlaybackSpeeds.next(after: 1, faster: false), 0.75)
        XCTAssertEqual(PlaybackSpeeds.next(after: 1.1, faster: true), 1.25)
        XCTAssertEqual(PlaybackSpeeds.next(after: 1.1, faster: false), 1)
        XCTAssertNil(PlaybackSpeeds.next(after: 3, faster: true))
        XCTAssertNil(PlaybackSpeeds.next(after: 0.5, faster: false))
    }

    func testSleepTimerInWords() {
        XCTAssertEqual(SpokenText.sleepTimer(remaining: nil, atEndOfChapter: false), "Off")
        XCTAssertEqual(SpokenText.sleepTimer(remaining: 0, atEndOfChapter: false), "Off")
        XCTAssertEqual(SpokenText.sleepTimer(remaining: 750, atEndOfChapter: false), "12 minutes left")
        XCTAssertEqual(SpokenText.sleepTimer(remaining: 30, atEndOfChapter: false), "Less than a minute left")
        // Said "Off" before: this timer has no remaining time.
        XCTAssertEqual(SpokenText.sleepTimer(remaining: nil, atEndOfChapter: true), "At the end of the chapter")
    }

    func testMiniPlayer() {
        XCTAssertEqual(SpokenText.nowPlaying(title: "The Lantern Keeper", author: "Mara Ellison"),
                       "Now playing: The Lantern Keeper, by Mara Ellison")
        XCTAssertEqual(SpokenText.playbackState(isPlaying: true, chapter: "Chapter 9"), "Playing, Chapter 9")
        XCTAssertEqual(SpokenText.playbackState(isPlaying: false, isBuffering: true), "Paused")
        XCTAssertEqual(SpokenText.playbackState(isPlaying: true, isBuffering: true), "Buffering")
    }

    func testChapterAndSession() {
        XCTAssertEqual(SpokenText.chapter(title: "Prologue", duration: 1830), "Prologue, 30 minutes")
        XCTAssertEqual(SpokenText.chapter(title: "Prologue", duration: nil), "Prologue")
        XCTAssertEqual(SpokenText.session(date: "Dec 26, 8:15 PM", start: 3600, end: 5400, chapter: "Chapter 3"),
                       "Dec 26, 8:15 PM, from 1 hour to 1 hour 30 minutes, 30 minutes, Chapter 3")
        XCTAssertEqual(SpokenText.session(date: "Today", start: 60, end: nil, chapter: nil),
                       "Today, from 1 minute, in progress")
    }

    // MARK: - Books

    func testBookCardSaysTitleAuthorProgress() {
        let book = Audiobook(id: 1, title: "The Lantern Keeper", author: "Mara Ellison", duration: 22_154,
                             progress: Progress(position: 7754, completed: 0))
        XCTAssertEqual(SpokenText.book(book), "The Lantern Keeper, by Mara Ellison, 35% listened, 4 hours left")
    }

    func testBookCardWithoutAuthorOrProgress() {
        XCTAssertEqual(SpokenText.book(Audiobook(id: 1, title: "Untold")), "Untold")
        XCTAssertEqual(SpokenText.book(Audiobook(id: 1, title: "Untold", author: "")), "Untold")
    }

    func testProgress() {
        XCTAssertNil(SpokenText.progress(position: 0, duration: 3600, completed: false))
        XCTAssertEqual(SpokenText.progress(position: 3600, duration: 3600, completed: true), "Completed")
        XCTAssertEqual(SpokenText.progress(position: 60, duration: nil, completed: false), "Started")
        XCTAssertEqual(SpokenText.progress(position: 60, duration: 36_060, completed: false),
                       "Less than 1% listened, 10 hours left")
        XCTAssertEqual(SpokenText.progress(position: 5000, duration: 3600, completed: false), "100% listened")
    }

    func testBookRowDetails() {
        let book = Audiobook(id: 1, title: "The Salt Road", author: "Mara Ellison", narrator: "Theo Brandt",
                             series: "Harbour Lights", seriesPosition: 2, duration: 50_400, userRating: 4,
                             isQueued: true)
        XCTAssertEqual(
            SpokenText.book(book, details: [.seriesPosition, .narrator, .duration, .rating]),
            "The Salt Road, by Mara Ellison, Book 2, Narrated by Theo Brandt, 14 hours long, 4 stars, In reading list"
        )
        XCTAssertEqual(SpokenText.book(book, leading: "Number 1", inReadingList: true),
                       "Number 1, The Salt Road, by Mara Ellison")
    }

    func testLinkedServerBook() {
        let source = BookSource(id: 1, name: "Sam")
        let book = Audiobook(id: 1, title: "Untold", source: source, available: false)
        XCTAssertEqual(SpokenText.book(book), "Untold, From Sam's library, Offline")
        // A downloaded one plays all the same.
        XCTAssertEqual(SpokenText.book(book, details: [.downloaded]), "Untold, Downloaded, From Sam's library")
    }

    func testSeriesNumberAndRating() {
        XCTAssertEqual(SpokenText.seriesNumber(1), "1")
        XCTAssertEqual(SpokenText.seriesNumber(2.5), "2.5")
        XCTAssertEqual(SpokenText.rating(1), "1 star")
        XCTAssertEqual(SpokenText.rating(4.5), "4.5 stars")
    }

    // MARK: - Lists

    func testSeriesAndAuthor() throws {
        let series = try JSONDecoder().decode(SeriesInfo.self, from: Data("""
        {"series":"Harbour Lights","book_count":3,"average_rating":4.5}
        """.utf8))
        XCTAssertEqual(SpokenText.series(series, authors: ["Mara Ellison"], completed: 1),
                       "Harbour Lights, by Mara Ellison, 3 books, 1 completed, 4.5 stars")

        let author = try JSONDecoder().decode(AuthorInfo.self, from: Data("""
        {"author":"Ivo Hartmann","book_count":1}
        """.utf8))
        XCTAssertEqual(SpokenText.author(author, series: [], totalDuration: 32_400, completed: 0),
                       "Ivo Hartmann, 1 book, 9 hours")
    }

    func testCollectionAndWishlist() throws {
        let collection = try JSONDecoder().decode(Collection.self, from: Data("""
        {"id":1,"name":"Rainy Sundays","user_id":2,"book_count":2,"is_public":1,"is_owner":0,"creator_username":"kim"}
        """.utf8))
        XCTAssertEqual(SpokenText.collection(collection), "Rainy Sundays, 2 books, Public, Made by kim")

        let line = WishlistItem(id: 1, text: "Tin Harbour", addedBy: nil, canEdit: false)
        XCTAssertEqual(SpokenText.wishlist(Wishlist(name: "Wishlist", isPublic: false, canManage: true, items: [line])),
                       "Wishlist, Private, 1 line")
        XCTAssertEqual(SpokenText.wishlist(Wishlist(name: "To find", isPublic: true, canManage: true, items: [])),
                       "To find, Wishlist, Public, 0 lines")
    }

    // MARK: - Downloads, dates, search

    func testDownloadButton() {
        XCTAssertEqual(SpokenText.download(.notDownloaded).label, "Download")
        let running = SpokenText.download(.downloading(progress: 0.47))
        XCTAssertEqual(running.label, "Cancel download")
        XCTAssertEqual(running.value, "Downloading, 40%")
        XCTAssertEqual(SpokenText.download(.downloading(progress: -1)).value, "Downloading")
        XCTAssertEqual(SpokenText.download(.failed(message: "x")).label, "Retry download")
    }

    func testAgo() {
        XCTAssertEqual(SpokenText.ago(5), "Just now")
        XCTAssertEqual(SpokenText.ago(300), "5 minutes ago")
        XCTAssertEqual(SpokenText.ago(3700), "1 hour ago")
        XCTAssertEqual(SpokenText.ago(200_000), "2 days ago")
        XCTAssertNil(SpokenText.ago(700_000))
    }

    func testSearchResults() {
        XCTAssertEqual(SpokenText.searchResults(books: 0, series: 0, authors: 0), "No results")
        XCTAssertEqual(SpokenText.searchResults(books: 3, series: 1, authors: 1), "Found 3 books, 1 series, 1 author")
    }

    // MARK: - Text size

    /// Text has no upper limit; symbols do, because their buttons stay the same.
    func testOnlySymbolsAndDisplayTextAreLimited() {
        for font: SapphoFont in [.sapphoTitle, .sapphoHeadline, .sapphoBody, .sapphoCaption, .sapphoSmall, .sapphoTiny] {
            XCTAssertEqual(font.maxScale, .infinity)
        }
        XCTAssertLessThan(SapphoFont.sapphoIconSmall.maxScale, 2)
    }
}
