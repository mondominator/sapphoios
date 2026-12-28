#if DEBUG
import UIKit

/// A small made-up library served in-process, with everything the screens can
/// show: covers, chapters, progress, ratings, reviews, collections, a wishlist.
/// For the accessibility audits, and for looking at screens without a server.
///
/// `-uiTestBookshelf` signs in and loads a paused book into the player.
enum UITestBookshelf {
    static let argument = "-uiTestBookshelf"
    static let host = "sappho.bookshelf"

    @MainActor
    static func apply(authRepository: AuthRepository, audioPlayer: AudioPlayerService) {
        URLProtocol.registerClass(UITestBookshelfServer.self)
        authRepository.useInMemorySession(serverURL: URL(string: "http://\(host)")!, token: "ui-test")

        let book = Audiobook(
            id: 1, title: "The Lantern Keeper", author: "Mara Ellison", narrator: "Theo Brandt",
            series: "Harbour Lights", seriesPosition: 1, duration: 43_200,
            progress: Progress(position: 15_120, completed: 0), chapters: chapters
        )
        audioPlayer.currentAudiobook = book
        audioPlayer.duration = 43_200
        audioPlayer.position = 15_120
        audioPlayer.currentChapter = chapters[8]
    }

    static let chapters: [Chapter] = (1...24).map { number in
        Chapter(id: 100 + number, audiobookId: 1, chapterNumber: number,
                startTime: Double(number - 1) * 1800, duration: 1800,
                title: number == 9 ? "Chapter 9: The Storm Bell" : "Chapter \(number)")
    }
}

/// Answers from the tables below; every other request fails as if the server
/// were down, never with a 401.
final class UITestBookshelfServer: URLProtocol {
    private typealias Row = [String: Any]

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == UITestBookshelf.host
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let (type, data) = Self.answer(to: url) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    // MARK: - Books

    private static let books: [Row] = [
        book(1, "The Lantern Keeper", "Mara Ellison", series: "Harbour Lights", number: 1, hours: 12, position: 15_120, queued: true, rating: 4),
        book(2, "The Salt Road", "Mara Ellison", series: "Harbour Lights", number: 2, hours: 14, position: 50_400, completed: true, rating: 5),
        book(3, "A Tide of Glass", "Mara Ellison", series: "Harbour Lights", number: 3, hours: 13),
        book(4, "Orchard of Clocks", "Ivo Hartmann", series: nil, number: nil, hours: 9, position: 3_000),
        book(5, "Quiet Engines", "Priya Anand", series: "The Foundry", number: 1, hours: 11, queued: true),
        book(6, "Nine Winters in the House on Alder Street", "Josephine Marchetti", series: nil, number: nil, hours: 17),
    ]

    private static func book(
        _ id: Int, _ title: String, _ author: String, series: String?, number: Int?, hours: Int,
        position: Int = 0, completed: Bool = false, queued: Bool = false, rating: Int? = nil
    ) -> Row {
        var row: Row = [
            "id": id, "title": title, "author": author, "narrator": "Theo Brandt",
            "duration": hours * 3600, "genre": id == 5 ? "Science Fiction" : "Fantasy",
            "published_year": 2019 + id, "file_count": 1, "is_favorite": queued, "is_queued": queued,
            "description": "When the harbour light goes out for the first time in a hundred years, the keeper's "
                + "daughter has one night to find out who wanted it dark. A story about storms, debts and the "
                + "people who stay awake so that others can sleep. The first book of a series.",
        ]
        if let series { row["series"] = series }
        if let number { row["series_position"] = number }
        if let rating { row["user_rating"] = rating }
        if position > 0 { row["progress"] = ["position": position, "completed": completed ? 1 : 0] }
        return row
    }

    private static func books(_ ids: Int...) -> [Row] { ids.map { books[$0 - 1] } }

    // MARK: - Answers

    private static func answer(to url: URL) -> (type: String, data: Data)? {
        let parts = url.pathComponents
        if parts.last == "cover", let id = Int(parts.dropLast().last ?? ""), let cover = cover(id: id) {
            return ("image/png", cover)
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let json = json(path: url.path, query: { name in query.first { $0.name == name }?.value }),
              let data = try? JSONSerialization.data(withJSONObject: json, options: .fragmentsAllowed) else { return nil }
        return ("application/json", data)
    }

    private static func json(path: String, query: (String) -> String?) -> Any? {
        switch path {
        case "/api/audiobooks": return page(query)
        case "/api/audiobooks/meta/stats": return ["totalBooks": books.count, "totalDuration": 273_600]
        case "/api/audiobooks/meta/in-progress": return books(1, 4)
        case "/api/audiobooks/meta/up-next": return books(5, 3)
        case "/api/audiobooks/meta/recent": return books(6, 5, 4, 3)
        case "/api/audiobooks/meta/finished": return books(2)
        case "/api/audiobooks/favorites": return books(1, 5)
        case "/api/audiobooks/meta/series":
            return [["series": "Harbour Lights", "book_count": 3, "average_rating": 4.5],
                    ["series": "The Foundry", "book_count": 1]] as [Row]
        case "/api/audiobooks/meta/authors":
            return [["author": "Mara Ellison", "book_count": 3], ["author": "Ivo Hartmann", "book_count": 1],
                    ["author": "Priya Anand", "book_count": 1], ["author": "Josephine Marchetti", "book_count": 1]] as [Row]
        case "/api/audiobooks/meta/genres":
            return [["genre": "Fantasy", "count": 5], ["genre": "Science Fiction", "count": 1]] as [Row]
        case "/api/linked-servers/sources": return [Row]()
        case "/api/collections": return [collection]
        case "/api/collections/1": return collection.merging(["books": books(4, 6)]) { $1 }
        case "/api/collections/for-book/1": return [Row]()
        case "/api/wishlist":
            let lines: [Row] = [["id": 1, "text": "Tin Harbour", "added_by": "Sam", "can_edit": true],
                                ["id": 2, "text": "Anything new by Ivo Hartmann", "added_by": "Kim", "can_edit": true]]
            return ["can_create": false, "wishlist": [
                "name": "Wishlist", "is_public": true, "can_manage": true, "items": lines,
            ] as Row] as Row
        case "/api/notifications":
            return [["id": 5, "type": "new_audiobook", "title": "New audiobook",
                     "message": "\"Quiet Engines\" was added to the library",
                     "created_at": "2026-12-26 10:00:00", "is_read": 0]] as [Row]
        case "/api/notifications/unread-count": return ["count": 1]
        case "/api/profile":
            return ["id": 1, "username": "reader", "display_name": "Alex Reader", "email": "reader@example.com",
                    "is_admin": 0, "created_at": "2026-01-15T10:00:00Z"] as Row
        case "/api/profile/stats":
            return ["totalListenTime": 451_800, "booksStarted": 9, "booksCompleted": 6, "currentlyListening": 2,
                    "recentActivity": books(1, 2, 4).map { book -> Row in
                        let progress = book["progress"] as? [String: Int]
                        return ["id": book["id"]!, "title": book["title"]!, "author": book["author"]!,
                                "duration": book["duration"]!, "position": progress?["position"] ?? 0,
                                "completed": progress?["completed"] ?? 0]
                    }] as Row
        case "/api/health": return ["status": "ok", "version": "1.0.0"]
        case "/api/settings/ai/status": return ["configured": false]
        default: return bookJSON(path: path)
        }
    }

    private static let collection: Row = [
        "id": 1, "name": "Rainy Sundays", "description": "For long afternoons", "user_id": 1,
        "book_count": 2, "book_ids": [4, 6], "is_public": 1, "is_owner": 1,
    ]

    private static func page(_ query: (String) -> String?) -> Row {
        guard Int(query("offset") ?? "0") == 0 else { return ["audiobooks": [Row](), "total": books.count] }
        let found = books.filter { book in
            for name in ["author", "series", "genre"] {
                if let wanted = query(name), book[name] as? String != wanted { return false }
            }
            guard let text = query("search")?.lowercased() else { return true }
            return ["title", "author", "series"].contains { (book[$0] as? String)?.lowercased().contains(text) == true }
        }
        return ["audiobooks": found, "total": found.count]
    }

    /// `/api/audiobooks/<id>...` and `/api/ratings/audiobook/<id>...`
    private static func bookJSON(path: String) -> Any? {
        let parts = path.split(separator: "/").map(String.init)
        guard let place = parts.firstIndex(where: { Int($0) != nil }), let id = Int(parts[place]),
              books.indices.contains(id - 1) else { return nil }
        let rest = parts[(place + 1)...].joined(separator: "/")
        switch (parts[1], rest) {
        case ("audiobooks", ""): return books[id - 1]
        case ("audiobooks", "chapters"):
            return UITestBookshelf.chapters.map {
                ["id": $0.id, "audiobook_id": id, "chapter_number": $0.chapterNumber,
                 "start_time": $0.startTime, "duration": $0.duration ?? 0, "title": $0.title ?? ""] as Row
            }
        case ("audiobooks", "sessions"):
            return ["sessions": [["id": 1, "started_at": "2026-12-26T20:15:00Z", "start_position": 12_000,
                                  "end_position": 15_120]] as [Row]] as Row
        case ("audiobooks", "favorite/toggle"):
            return ["success": true, "is_favorite": books[id - 1]["is_favorite"] as? Bool != true]
        case ("ratings", ""):
            return ["id": 1, "user_id": 1, "audiobook_id": id, "rating": 4] as Row
        case ("ratings", "average"): return ["average": 4.5, "count": 2] as Row
        case ("ratings", "all"):
            return [["id": 2, "user_id": 2, "audiobook_id": id, "rating": 5, "display_name": "Sam",
                     "review": "Listened to it twice.", "created_at": "2026-12-20T10:00:00Z"]] as [Row]
        default: return nil
        }
    }

    // MARK: - Covers

    private static func cover(id: Int) -> Data? {
        let size = CGSize(width: 600, height: 600)
        return UIGraphicsImageRenderer(size: size).pngData { context in
            UIColor(hue: CGFloat(id % 7) / 7, saturation: 0.55, brightness: 0.45, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.white.withAlphaComponent(0.2).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 150, y: 110, width: 300, height: 300))
        }
    }
}
#endif
