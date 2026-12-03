import XCTest
@testable import Sappho

/// Sappho Wrap: the year-end listening story. Covers decoding the server's
/// contract, which cards play, when the entry points show, and the copy's
/// number formatting.
final class WrapTests: XCTestCase {

    // MARK: - Fixtures

    static let fullJSON = """
    {
      "year": 2026,
      "window": { "opens": "2026-12-01", "closes": "2027-01-07", "open": true },
      "eligible": true,
      "since": "2026-03-20",
      "totalSeconds": 1123200,
      "booksFinished": 27,
      "booksStarted": 9,
      "longestFinished": { "id": 12, "title": "The Long One", "author": "A. Author", "durationSeconds": 162000 },
      "topBooks": [
        { "id": 3, "title": "First", "author": "One", "seconds": 75600 },
        { "id": 4, "title": "Second", "author": null, "seconds": 50000 },
        { "id": 5, "title": "Third", "author": "Three", "seconds": 40000 }
      ],
      "topAuthor": { "name": "One", "seconds": 208800, "bookCount": 6 },
      "topGenre": { "name": "Fantasy", "seconds": 400000 },
      "listenerType": "night_owl",
      "peakHour": 22,
      "biggestDay": { "date": "2026-08-09", "seconds": 25200 },
      "longestStreakDays": 23
    }
    """

    static let allNullJSON = """
    {
      "year": 2026,
      "window": { "opens": "2026-12-01", "closes": "2027-01-07", "open": true },
      "eligible": false,
      "since": null,
      "totalSeconds": 0,
      "booksFinished": 0,
      "booksStarted": 0,
      "longestFinished": null,
      "topBooks": [],
      "topAuthor": null,
      "topGenre": null,
      "listenerType": null,
      "peakHour": null,
      "biggestDay": null,
      "longestStreakDays": 0
    }
    """

    /// Outside the window the server sends no stats at all to non-admins.
    static let closedNoStatsJSON = """
    { "year": 2026, "window": { "opens": "2026-12-01", "closes": "2027-01-07", "open": false }, "eligible": false }
    """

    static func decode(_ json: String) throws -> Wrap {
        try JSONDecoder().decode(Wrap.self, from: Data(json.utf8))
    }

    static func full() -> Wrap { try! decode(fullJSON) }

    // MARK: - Decoding

    func testDecodesFullFixture() throws {
        let wrap = try Self.decode(Self.fullJSON)
        XCTAssertEqual(wrap.year, 2026)
        XCTAssertEqual(wrap.window, Wrap.Window(opens: "2026-12-01", closes: "2027-01-07", open: true))
        XCTAssertTrue(wrap.eligible)
        XCTAssertEqual(wrap.since, "2026-03-20")
        XCTAssertEqual(wrap.totalSeconds, 1123200)
        XCTAssertEqual(wrap.booksFinished, 27)
        XCTAssertEqual(wrap.booksStarted, 9)
        XCTAssertEqual(wrap.longestFinished?.id, 12)
        XCTAssertEqual(wrap.longestFinished?.durationSeconds, 162000)
        XCTAssertEqual(wrap.topBooks.map(\.id), [3, 4, 5])
        XCTAssertNil(wrap.topBooks[1].author)
        XCTAssertEqual(wrap.topAuthor, Wrap.TopAuthor(name: "One", seconds: 208800, bookCount: 6))
        XCTAssertEqual(wrap.topGenre?.name, "Fantasy")
        XCTAssertEqual(wrap.listenerType, .nightOwl)
        XCTAssertEqual(wrap.peakHour, 22)
        XCTAssertEqual(wrap.biggestDay, Wrap.BiggestDay(date: "2026-08-09", seconds: 25200))
        XCTAssertEqual(wrap.longestStreakDays, 23)
    }

    func testDecodesAllNullFixture() throws {
        let wrap = try Self.decode(Self.allNullJSON)
        XCTAssertFalse(wrap.eligible)
        XCTAssertNil(wrap.since)
        XCTAssertNil(wrap.longestFinished)
        XCTAssertTrue(wrap.topBooks.isEmpty)
        XCTAssertNil(wrap.topAuthor)
        XCTAssertNil(wrap.topGenre)
        XCTAssertNil(wrap.listenerType)
        XCTAssertNil(wrap.peakHour)
        XCTAssertNil(wrap.biggestDay)
    }

    func testDecodesClosedWindowWithoutStatKeys() throws {
        let wrap = try Self.decode(Self.closedNoStatsJSON)
        XCTAssertFalse(wrap.window.open)
        XCTAssertFalse(wrap.eligible)
        XCTAssertEqual(wrap.totalSeconds, 0)
        XCTAssertTrue(wrap.topBooks.isEmpty)
    }

    func testUnknownListenerTypeDecodesAsNil() throws {
        let json = Self.fullJSON.replacingOccurrences(of: "\"night_owl\"", with: "\"insomniac\"")
        XCTAssertNil(try Self.decode(json).listenerType)
    }

    // MARK: - Cards

    func testFullWrapPlaysAllEightCards() {
        XCTAssertEqual(WrapPolicy.cards(for: Self.full()),
                       [.intro, .totalTime, .finished, .bookOfTheYear, .topBooks, .authorAndGenre, .habits, .summary])
    }

    func testAllNullWrapSkipsEveryDataCard() throws {
        var wrap = try Self.decode(Self.allNullJSON)
        wrap.totalSeconds = 7200
        XCTAssertEqual(WrapPolicy.cards(for: wrap), [.intro, .totalTime, .summary])
    }

    func testNoFinishedBooksStillShowsStartedCard() {
        var wrap = Self.full()
        wrap.booksFinished = 0
        wrap.longestFinished = nil
        XCTAssertTrue(WrapPolicy.cards(for: wrap).contains(.finished))
    }

    func testOneBookShowsBookOfTheYearButNoTopList() {
        var wrap = Self.full()
        wrap.topBooks = Array(wrap.topBooks.prefix(1))
        let cards = WrapPolicy.cards(for: wrap)
        XCTAssertTrue(cards.contains(.bookOfTheYear))
        XCTAssertFalse(cards.contains(.topBooks))
    }

    func testGenreWithoutAuthorKeepsTheCard() {
        var wrap = Self.full()
        wrap.topAuthor = nil
        XCTAssertTrue(WrapPolicy.cards(for: wrap).contains(.authorAndGenre))
        wrap.topGenre = nil
        XCTAssertFalse(WrapPolicy.cards(for: wrap).contains(.authorAndGenre))
    }

    func testHabitsCardNeedsSomeHabitData() {
        var wrap = Self.full()
        wrap.listenerType = nil
        wrap.peakHour = nil
        wrap.biggestDay = nil
        wrap.longestStreakDays = 0
        XCTAssertFalse(WrapPolicy.cards(for: wrap).contains(.habits))
        wrap.longestStreakDays = 1
        XCTAssertFalse(WrapPolicy.cards(for: wrap).contains(.habits), "a one-day streak is not a habit")
        wrap.longestStreakDays = 2
        XCTAssertTrue(WrapPolicy.cards(for: wrap).contains(.habits))
    }

    // MARK: - Entry points

    func testEntryShowsOnlyWhenEligibleAndWindowOpenOrAdmin() {
        var wrap = Self.full()
        XCTAssertTrue(WrapPolicy.showsEntry(wrap, isAdmin: false))

        wrap.window.open = false
        XCTAssertFalse(WrapPolicy.showsEntry(wrap, isAdmin: false))
        XCTAssertTrue(WrapPolicy.showsEntry(wrap, isAdmin: true), "admins can preview any time")

        wrap.eligible = false
        XCTAssertFalse(WrapPolicy.showsEntry(wrap, isAdmin: true))
        wrap.window.open = true
        XCTAssertFalse(WrapPolicy.showsEntry(wrap, isAdmin: false))

        XCTAssertFalse(WrapPolicy.showsEntry(nil, isAdmin: true), "no wrap (404, error) hides everything")
    }

    func testBannerDismissalIsPerYear() {
        let suite = "WrapTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let dismissals = WrapDismissals(defaults: defaults)

        let wrap2026 = Self.full()
        XCTAssertTrue(WrapPolicy.showsBanner(wrap2026, isAdmin: false, dismissals: dismissals))

        dismissals.dismiss(year: 2026)
        XCTAssertTrue(defaults.bool(forKey: "wrapDismissed.2026"))
        XCTAssertFalse(WrapPolicy.showsBanner(wrap2026, isAdmin: false, dismissals: dismissals))
        XCTAssertTrue(WrapPolicy.showsEntry(wrap2026, isAdmin: false), "the Profile row is not dismissible")

        var wrap2027 = wrap2026
        wrap2027.year = 2027
        XCTAssertTrue(WrapPolicy.showsBanner(wrap2027, isAdmin: false, dismissals: dismissals),
                      "next December shows again")
    }

    func testBannerHiddenWhenEntryHidden() {
        let defaults = UserDefaults(suiteName: "WrapTests.\(UUID().uuidString)")!
        var wrap = Self.full()
        wrap.eligible = false
        XCTAssertFalse(WrapPolicy.showsBanner(wrap, isAdmin: true, dismissals: WrapDismissals(defaults: defaults)))
    }

    // MARK: - Formatting

    func testHoursAndDays() {
        XCTAssertEqual(WrapFormat.hours(1123200), "312 hours")
        XCTAssertEqual(WrapFormat.days(1123200), "13 days")
        XCTAssertEqual(WrapFormat.hours(3600), "1 hour")
        XCTAssertEqual(WrapFormat.hours(5400), "2 hours")
        XCTAssertEqual(WrapFormat.hours(1800), "30 minutes")
        XCTAssertEqual(WrapFormat.hours(4_000_000).filter(\.isNumber), "1111", "grouped per locale")
        XCTAssertEqual(WrapFormat.hours(60), "1 minute")
        XCTAssertEqual(WrapFormat.days(86400), "1 day")
        XCTAssertEqual(WrapFormat.days(129600), "1.5 days")
        XCTAssertNil(WrapFormat.days(80000), "under a day has no day comparison")
    }

    func testShortHours() {
        XCTAssertEqual(WrapFormat.shortHours(162000), "45 h")
        XCTAssertEqual(WrapFormat.shortHours(2400), "40 min")
    }

    func testCounts() {
        XCTAssertEqual(WrapFormat.books(1), "1 book")
        XCTAssertEqual(WrapFormat.books(27), "27 books")
        XCTAssertEqual(WrapFormat.streak(1), "1 day")
        XCTAssertEqual(WrapFormat.streak(23), "23 days")
    }

    func testDates() {
        XCTAssertEqual(WrapFormat.monthDay("2026-03-20", locale: Locale(identifier: "en_US")), "Mar 20")
        XCTAssertEqual(WrapFormat.monthDay("2026-08-09", locale: Locale(identifier: "en_US")), "Aug 9")
        XCTAssertNil(WrapFormat.monthDay("not a date", locale: Locale(identifier: "en_US")))
    }

    func testHourOfDay() {
        let us = WrapFormat.hourOfDay(22, locale: Locale(identifier: "en_US"))
        XCTAssertTrue(us.hasPrefix("10") && us.hasSuffix("PM"), us)
        XCTAssertEqual(WrapFormat.hourOfDay(22, locale: Locale(identifier: "en_GB")), "22:00")
    }

    func testListenerTypeCopy() {
        XCTAssertEqual(Wrap.ListenerType.nightOwl.title, "Night owl")
        XCTAssertEqual(Wrap.ListenerType.earlyBird.intro, "You're an")
        XCTAssertEqual(Wrap.ListenerType.daytime.intro, "You're a")
        XCTAssertEqual(Wrap.ListenerType.evening.title, "Evening listener")
    }

    // MARK: - Cover colour

    func testCoverPaletteDarkensBrightCovers() {
        let palette = WrapPalette.forCover(average: (red: 1.0, green: 0.9, blue: 0.2))
        XCTAssertLessThanOrEqual(palette.backgroundBrightness, WrapPalette.maxBackgroundBrightness)
        XCTAssertGreaterThan(palette.textBrightness, 0.9)
    }

    func testCoverPaletteHandlesGrey() {
        let palette = WrapPalette.forCover(average: (red: 0.5, green: 0.5, blue: 0.5))
        XCTAssertLessThanOrEqual(palette.backgroundBrightness, WrapPalette.maxBackgroundBrightness)
    }
}

// MARK: - API

final class WrapAPITests: XCTestCase {
    private var authRepo: AuthRepository!
    private var api: SapphoAPI!

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        authRepo = AuthRepository()
        authRepo.clear()
        let user = try! JSONDecoder().decode(LoginUser.self, from: Data(#"{"id":1,"username":"u","is_admin":0}"#.utf8))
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

    func testFetchWrapSendsYearAndTimeZone() async throws {
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
             Data(WrapTests.fullJSON.utf8))
        }
        let wrap = try await api.fetchWrap(year: 2026, tz: "America/Denver")
        XCTAssertEqual(wrap.totalSeconds, 1123200)

        let url = try XCTUnwrap(MockURLProtocol.capturedRequests.last?.url)
        XCTAssertEqual(url.path, "/api/profile/wrap")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "tz" }?.value, "America/Denver")
        XCTAssertEqual(query.first { $0.name == "year" }?.value, "2026")
    }

    func testFetchWrapOmitsYearWhenNil() async throws {
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
             Data(WrapTests.fullJSON.utf8))
        }
        _ = try await api.fetchWrap(year: nil, tz: "UTC")
        let url = try XCTUnwrap(MockURLProtocol.capturedRequests.last?.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertNil(query.first { $0.name == "year" })
    }

    @MainActor
    func testOlderServer404HidesEverything() async {
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!,
             Data(#"{"error":"Not found"}"#.utf8))
        }
        let model = WrapViewModel(defaults: UserDefaults(suiteName: "WrapAPITests.\(UUID().uuidString)")!)
        model.wrap = WrapTests.full() // a stale wrap from before must not linger
        await model.load(api: api)
        XCTAssertNil(model.wrap)
        XCTAssertFalse(model.showsEntry(isAdmin: true))
        XCTAssertFalse(model.showsBanner(isAdmin: true))
        XCTAssertTrue(authRepo.isAuthenticated, "a 404 never signs out")
    }

    /// A's response must never land under B: start a load as account A,
    /// switch to account B while it is in flight, then let A's answer arrive.
    @MainActor
    func testResponseForPreviousAccountIsDropped() async {
        let started = expectation(description: "request sent")
        let gate = DispatchSemaphore(value: 0)
        MockURLProtocol.requestHandler = { request in
            started.fulfill()
            gate.wait()
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(WrapTests.fullJSON.utf8))
        }
        let model = WrapViewModel(defaults: UserDefaults(suiteName: "WrapAPITests.\(UUID().uuidString)")!)
        let load = Task { await model.load(api: api) }
        await fulfillment(of: [started], timeout: 5)

        let userB = try! JSONDecoder().decode(LoginUser.self, from: Data(#"{"id":2,"username":"b","is_admin":0}"#.utf8))
        authRepo.store(serverURL: URL(string: "https://sappho.test.com")!, token: "t-b", refreshToken: nil, user: userB)
        gate.signal()
        await load.value

        XCTAssertNil(model.wrap, "account B must not see account A's wrap")
    }

    @MainActor
    func testAccountChangeClearsWrapAndClosesStory() {
        let model = WrapViewModel(defaults: UserDefaults(suiteName: "WrapAPITests.\(UUID().uuidString)")!)
        model.wrap = WrapTests.full()
        model.isStoryPresented = true
        model.accountChanged(to: "https://sappho.test.com|2")
        XCTAssertNil(model.wrap)
        XCTAssertFalse(model.isStoryPresented)

        model.wrap = WrapTests.full()
        model.isStoryPresented = true
        model.accountChanged(to: nil) // logout
        XCTAssertNil(model.wrap)
        XCTAssertFalse(model.isStoryPresented)
    }

    @MainActor
    func testLoadedWrapShowsBannerUntilDismissed() async {
        MockURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
             Data(WrapTests.fullJSON.utf8))
        }
        let model = WrapViewModel(defaults: UserDefaults(suiteName: "WrapAPITests.\(UUID().uuidString)")!)
        await model.load(api: api)
        XCTAssertTrue(model.showsBanner(isAdmin: false))
        model.dismissBanner()
        XCTAssertFalse(model.showsBanner(isAdmin: false))
        XCTAssertTrue(model.showsEntry(isAdmin: false))
    }
}
