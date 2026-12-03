import Foundation

/// The listener's year on Sappho (`GET /api/profile/wrap`, server 0.17.9+).
///
/// Keys are camelCase on the wire. Decoding is lenient: outside the December
/// window the server sends non-admins only `year`, `window` and `eligible`,
/// so every stat defaults to zero/empty/nil when missing.
struct Wrap: Codable, Equatable {
    struct Window: Codable, Equatable {
        var opens: String
        var closes: String
        var open: Bool
    }

    struct LongestBook: Codable, Equatable {
        let id: Int
        let title: String
        let author: String?
        let durationSeconds: Int
    }

    struct TopBook: Codable, Equatable, Identifiable {
        let id: Int
        let title: String
        let author: String?
        let seconds: Int
    }

    struct TopAuthor: Codable, Equatable {
        let name: String
        let seconds: Int
        let bookCount: Int
    }

    struct TopGenre: Codable, Equatable {
        let name: String
        let seconds: Int
    }

    struct BiggestDay: Codable, Equatable {
        let date: String
        let seconds: Int
    }

    enum ListenerType: String, Codable, Equatable {
        case earlyBird = "early_bird"
        case daytime
        case evening
        case nightOwl = "night_owl"

        /// "You're a" / "You're an", to sit above `title`.
        var intro: String { self == .earlyBird ? "You're an" : "You're a" }

        var title: String {
            switch self {
            case .earlyBird: return "Early bird"
            case .daytime: return "Daytime listener"
            case .evening: return "Evening listener"
            case .nightOwl: return "Night owl"
            }
        }
    }

    var year: Int
    var window: Window
    var eligible: Bool
    var since: String?
    var totalSeconds: Int
    var booksFinished: Int
    var booksStarted: Int
    var longestFinished: LongestBook?
    var topBooks: [TopBook]
    var topAuthor: TopAuthor?
    var topGenre: TopGenre?
    var listenerType: ListenerType?
    var peakHour: Int?
    var biggestDay: BiggestDay?
    var longestStreakDays: Int

    enum CodingKeys: String, CodingKey {
        case year, window, eligible, since, totalSeconds, booksFinished, booksStarted
        case longestFinished, topBooks, topAuthor, topGenre, listenerType, peakHour
        case biggestDay, longestStreakDays
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        year = try c.decode(Int.self, forKey: .year)
        window = try c.decode(Window.self, forKey: .window)
        eligible = try c.decodeIfPresent(Bool.self, forKey: .eligible) ?? false
        since = try c.decodeIfPresent(String.self, forKey: .since)
        totalSeconds = try c.decodeIfPresent(Int.self, forKey: .totalSeconds) ?? 0
        booksFinished = try c.decodeIfPresent(Int.self, forKey: .booksFinished) ?? 0
        booksStarted = try c.decodeIfPresent(Int.self, forKey: .booksStarted) ?? 0
        longestFinished = try? c.decodeIfPresent(LongestBook.self, forKey: .longestFinished)
        topBooks = (try? c.decodeIfPresent([TopBook].self, forKey: .topBooks)) ?? []
        topAuthor = try? c.decodeIfPresent(TopAuthor.self, forKey: .topAuthor)
        topGenre = try? c.decodeIfPresent(TopGenre.self, forKey: .topGenre)
        // A listener type this build does not know is dropped, not fatal.
        listenerType = try? c.decodeIfPresent(ListenerType.self, forKey: .listenerType)
        peakHour = try c.decodeIfPresent(Int.self, forKey: .peakHour)
        biggestDay = try? c.decodeIfPresent(BiggestDay.self, forKey: .biggestDay)
        longestStreakDays = try c.decodeIfPresent(Int.self, forKey: .longestStreakDays) ?? 0
    }
}
