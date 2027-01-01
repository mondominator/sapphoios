import Foundation

// MARK: - Audiobook
struct Audiobook: Codable, Identifiable, Hashable {
    let id: Int
    let title: String
    let subtitle: String?
    let author: String?
    let narrator: String?
    let series: String?
    let seriesPosition: Float?
    let seriesIndex: Float?
    let duration: Int?
    let genre: String?
    let normalizedGenre: String?
    let tags: String?
    let publishYear: Int?
    let copyrightYear: Int?
    let publisher: String?
    let isbn: String?
    let asin: String?
    let language: String?
    let rating: Float?
    let userRating: Float?
    let averageRating: Float?
    let abridged: Int?
    let description: String?
    let coverImage: String?
    let fileCount: Int
    let isMultiFile: Int?
    let createdAt: String
    var progress: Progress?
    let chapters: [Chapter]?
    let isFavorite: Bool
    let isQueued: Bool?
    let lastPlayed: String?
    /// Size in bytes of the book's audio on the server (`audiobooks.file_size`;
    /// the summed size for a multi-file book). Changes when the file is
    /// replaced or a multi-file book is merged, which is how a download learns
    /// it is out of date.
    let fileSize: Int64?
    /// The book's file on the server (`audiobooks.file_path`). Only its
    /// extension is used: an MP3 can't be served as HLS (`HLSCodecHint`).
    /// A linked server's book has `sappho-remote://<link>/<id>` (no extension).
    let filePath: String?
    /// The linked server this book is mirrored from; nil for this server's
    /// own books and for servers older than 0.16 (no linked servers).
    let source: BookSource?
    /// The server's `available` flag: false when the book can't be played
    /// right now (its linked server is offline, or a local file is missing).
    /// Nil when the server doesn't send it (older servers): treat as available.
    let available: Bool?
    /// Only for a book in `GET /api/collections/{id}`: whether this person may
    /// take it out of that collection. Nil from older servers.
    private(set) var canRemove: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, author, narrator, series, duration, genre, tags
        case publisher, isbn, asin, language, rating, description, chapters
        case seriesPosition = "series_position"
        case seriesIndex = "series_index"
        case normalizedGenre = "normalized_genre"
        case publishYear = "published_year"
        case copyrightYear = "copyright_year"
        case userRating = "user_rating"
        case averageRating = "average_rating"
        case abridged
        case coverImage = "cover_image"
        case fileCount = "file_count"
        case isMultiFile = "is_multi_file"
        case createdAt = "created_at"
        case progress
        case isFavorite = "is_favorite"
        case isQueued = "is_queued"
        case lastPlayed = "last_played"
        case fileSize = "file_size"
        case filePath = "file_path"
        case source, available
        case canRemove = "can_remove"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        narrator = try container.decodeIfPresent(String.self, forKey: .narrator)
        series = try container.decodeIfPresent(String.self, forKey: .series)
        seriesPosition = try container.decodeIfPresent(Float.self, forKey: .seriesPosition)
        seriesIndex = try container.decodeIfPresent(Float.self, forKey: .seriesIndex)
        duration = try container.decodeIfPresent(Int.self, forKey: .duration)
        genre = try container.decodeIfPresent(String.self, forKey: .genre)
        normalizedGenre = try container.decodeIfPresent(String.self, forKey: .normalizedGenre)
        tags = try container.decodeIfPresent(String.self, forKey: .tags)
        publishYear = try container.decodeIfPresent(Int.self, forKey: .publishYear)
        copyrightYear = try container.decodeIfPresent(Int.self, forKey: .copyrightYear)
        publisher = try container.decodeIfPresent(String.self, forKey: .publisher)
        isbn = try container.decodeIfPresent(String.self, forKey: .isbn)
        asin = try container.decodeIfPresent(String.self, forKey: .asin)
        language = try container.decodeIfPresent(String.self, forKey: .language)

        // rating can be String or Float from server
        if let ratingFloat = try? container.decodeIfPresent(Float.self, forKey: .rating) {
            rating = ratingFloat
        } else if let ratingString = try? container.decodeIfPresent(String.self, forKey: .rating),
                  let ratingFloat = Float(ratingString) {
            rating = ratingFloat
        } else {
            rating = nil
        }

        userRating = try container.decodeIfPresent(Float.self, forKey: .userRating)
        averageRating = try container.decodeIfPresent(Float.self, forKey: .averageRating)
        abridged = try container.decodeIfPresent(Int.self, forKey: .abridged)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        coverImage = try container.decodeIfPresent(String.self, forKey: .coverImage)
        fileCount = try container.decodeIfPresent(Int.self, forKey: .fileCount) ?? 1
        isMultiFile = try container.decodeIfPresent(Int.self, forKey: .isMultiFile)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        progress = try container.decodeIfPresent(Progress.self, forKey: .progress)
        chapters = try container.decodeIfPresent([Chapter].self, forKey: .chapters)

        // is_favorite can be Bool or Int (0/1) from server
        if let favBool = try? container.decodeIfPresent(Bool.self, forKey: .isFavorite) {
            isFavorite = favBool ?? false
        } else if let favInt = try? container.decodeIfPresent(Int.self, forKey: .isFavorite) {
            isFavorite = favInt == 1
        } else {
            isFavorite = false
        }

        // is_queued can be Bool or Int (0/1) from server
        if let queuedBool = try? container.decodeIfPresent(Bool.self, forKey: .isQueued) {
            isQueued = queuedBool
        } else if let queuedInt = try? container.decodeIfPresent(Int.self, forKey: .isQueued) {
            isQueued = queuedInt == 1
        } else {
            isQueued = nil
        }

        lastPlayed = try container.decodeIfPresent(String.self, forKey: .lastPlayed)

        // SQLite can hand back an integer column as a float; accept both.
        if let size = try? container.decodeIfPresent(Int64.self, forKey: .fileSize) {
            fileSize = size
        } else if let size = try? container.decodeIfPresent(Double.self, forKey: .fileSize) {
            fileSize = Int64(size)
        } else {
            fileSize = nil
        }
        filePath = try? container.decodeIfPresent(String.self, forKey: .filePath)
        canRemove = try? container.decodeIfPresent(Int.self, forKey: .canRemove)

        // Linked servers (server 0.16+). Both are optional and tolerant: a
        // malformed value must not make the whole book list fail to decode.
        source = (try? container.decodeIfPresent(BookSource.self, forKey: .source)) ?? nil
        if let flag = try? container.decodeIfPresent(Bool.self, forKey: .available) {
            available = flag
        } else if let flag = try? container.decodeIfPresent(Int.self, forKey: .available) {
            available = flag != 0
        } else {
            available = nil
        }
    }

    // Memberwise initializer for previews and testing
    init(
        id: Int,
        title: String,
        subtitle: String? = nil,
        author: String? = nil,
        narrator: String? = nil,
        series: String? = nil,
        seriesPosition: Float? = nil,
        seriesIndex: Float? = nil,
        duration: Int? = nil,
        genre: String? = nil,
        normalizedGenre: String? = nil,
        tags: String? = nil,
        publishYear: Int? = nil,
        copyrightYear: Int? = nil,
        publisher: String? = nil,
        isbn: String? = nil,
        asin: String? = nil,
        language: String? = nil,
        rating: Float? = nil,
        userRating: Float? = nil,
        averageRating: Float? = nil,
        abridged: Int? = nil,
        description: String? = nil,
        coverImage: String? = nil,
        fileCount: Int = 1,
        isMultiFile: Int? = nil,
        createdAt: String = "",
        progress: Progress? = nil,
        chapters: [Chapter]? = nil,
        isFavorite: Bool = false,
        isQueued: Bool? = nil,
        lastPlayed: String? = nil,
        fileSize: Int64? = nil,
        filePath: String? = nil,
        source: BookSource? = nil,
        available: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.author = author
        self.narrator = narrator
        self.series = series
        self.seriesPosition = seriesPosition
        self.seriesIndex = seriesIndex
        self.duration = duration
        self.genre = genre
        self.normalizedGenre = normalizedGenre
        self.tags = tags
        self.publishYear = publishYear
        self.copyrightYear = copyrightYear
        self.publisher = publisher
        self.isbn = isbn
        self.asin = asin
        self.language = language
        self.rating = rating
        self.userRating = userRating
        self.averageRating = averageRating
        self.abridged = abridged
        self.description = description
        self.coverImage = coverImage
        self.fileCount = fileCount
        self.isMultiFile = isMultiFile
        self.createdAt = createdAt
        self.progress = progress
        self.chapters = chapters
        self.isFavorite = isFavorite
        self.isQueued = isQueued
        self.lastPlayed = lastPlayed
        self.fileSize = fileSize
        self.filePath = filePath
        self.source = source
        self.available = available
    }

    /// Returns a copy of this audiobook with the chapters replaced.
    func withChapters(_ chapters: [Chapter]?) -> Audiobook {
        Audiobook(
            id: id,
            title: title,
            subtitle: subtitle,
            author: author,
            narrator: narrator,
            series: series,
            seriesPosition: seriesPosition,
            seriesIndex: seriesIndex,
            duration: duration,
            genre: genre,
            normalizedGenre: normalizedGenre,
            tags: tags,
            publishYear: publishYear,
            copyrightYear: copyrightYear,
            publisher: publisher,
            isbn: isbn,
            asin: asin,
            language: language,
            rating: rating,
            userRating: userRating,
            averageRating: averageRating,
            abridged: abridged,
            description: description,
            coverImage: coverImage,
            fileCount: fileCount,
            isMultiFile: isMultiFile,
            createdAt: createdAt,
            progress: progress,
            chapters: chapters,
            isFavorite: isFavorite,
            isQueued: isQueued,
            lastPlayed: lastPlayed,
            fileSize: fileSize,
            filePath: filePath,
            source: source,
            available: available
        )
    }

    /// True for a book mirrored from a linked server.
    var isRemote: Bool { source != nil }

    /// False only when the server says the book can't be played right now.
    var isAvailable: Bool { available ?? true }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: Audiobook, rhs: Audiobook) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - Linked servers

/// Where a linked server's book comes from (`source` on a book object).
struct BookSource: Codable, Hashable {
    let id: Int
    /// The admin-chosen label for the link, e.g. "Robert".
    let name: String
}

/// One entry of `GET /api/linked-servers/sources`.
struct LinkedSource: Codable, Identifiable, Hashable {
    let id: Int
    let name: String
    let available: Bool?
}

// MARK: - Progress
struct Progress: Codable {
    let id: Int?
    let userId: Int?
    let audiobookId: Int?
    let position: Int
    let completed: Int
    let lastListened: String?
    let updatedAt: String?
    let currentChapter: Int?

    enum CodingKeys: String, CodingKey {
        case id, position, completed
        case userId = "user_id"
        case audiobookId = "audiobook_id"
        case lastListened = "last_listened"
        case updatedAt = "updated_at"
        case currentChapter = "current_chapter"
    }

    init(position: Int, completed: Int) {
        self.id = nil
        self.userId = nil
        self.audiobookId = nil
        self.position = position
        self.completed = completed
        self.lastListened = nil
        self.updatedAt = nil
        self.currentChapter = nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int.self, forKey: .id)
        userId = try container.decodeIfPresent(Int.self, forKey: .userId)
        audiobookId = try container.decodeIfPresent(Int.self, forKey: .audiobookId)
        position = try container.decodeIfPresent(Int.self, forKey: .position) ?? 0
        completed = try container.decodeIfPresent(Int.self, forKey: .completed) ?? 0
        lastListened = try container.decodeIfPresent(String.self, forKey: .lastListened)
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        currentChapter = try container.decodeIfPresent(Int.self, forKey: .currentChapter)
    }

    var isCompleted: Bool {
        completed == 1
    }
}

// MARK: - Chapter
struct Chapter: Codable, Identifiable {
    let id: Int
    let audiobookId: Int
    let chapterNumber: Int
    let filePath: String?
    let startTime: Double
    let duration: Double?
    let fileSize: Int?
    let title: String?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, title, duration
        case audiobookId = "audiobook_id"
        case chapterNumber = "chapter_number"
        case filePath = "file_path"
        case startTime = "start_time"
        case fileSize = "file_size"
        case createdAt = "created_at"
    }

    init(id: Int, audiobookId: Int, chapterNumber: Int, startTime: Double, duration: Double?, title: String?) {
        self.id = id
        self.audiobookId = audiobookId
        self.chapterNumber = chapterNumber
        self.filePath = nil
        self.startTime = startTime
        self.duration = duration
        self.fileSize = nil
        self.title = title
        self.createdAt = nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        audiobookId = try container.decode(Int.self, forKey: .audiobookId)
        chapterNumber = try container.decodeIfPresent(Int.self, forKey: .chapterNumber) ?? 0
        filePath = try container.decodeIfPresent(String.self, forKey: .filePath)
        startTime = try container.decodeIfPresent(Double.self, forKey: .startTime) ?? 0
        duration = try container.decodeIfPresent(Double.self, forKey: .duration)
        fileSize = try container.decodeIfPresent(Int.self, forKey: .fileSize)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
    }
}

// MARK: - User
struct User: Codable, Identifiable {
    let id: Int
    let username: String?
    let email: String?
    let displayName: String?
    let isAdmin: Int
    let avatar: String?
    let mustChangePassword: Bool?
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, username, email, avatar
        case displayName = "display_name"
        case isAdmin = "is_admin"
        case mustChangePassword = "must_change_password"
        case createdAt = "created_at"
    }

    var isAdminUser: Bool {
        isAdmin == 1
    }
}

// MARK: - Auth Response
struct AuthResponse: Codable {
    let token: String
    let refreshToken: String?
    let user: LoginUser
    let mustChangePassword: Bool?

    enum CodingKeys: String, CodingKey {
        case token, user, refreshToken
        case mustChangePassword = "must_change_password"
    }
}

/// What the server answers to the right password of an account with two-step
/// sign-in. The token is good for a few minutes.
struct LoginCodeAnswer: Decodable {
    let mfaRequired: Bool
    let mfaToken: String

    enum CodingKeys: String, CodingKey {
        case mfaRequired = "mfa_required"
        case mfaToken = "mfa_token"
    }
}

struct LoginCodeRequired: Error {
    let mfaToken: String
}

// MARK: - Refresh Token Response
/// Returned by POST /api/auth/refresh. Both tokens rotate on every refresh,
/// so the new refreshToken must replace the stored one.
struct RefreshResponse: Codable {
    let token: String
    let refreshToken: String
}

// MARK: - Login User (minimal user info returned from login)
struct LoginUser: Codable {
    let id: Int
    let username: String
    let isAdmin: Int

    enum CodingKeys: String, CodingKey {
        case id, username
        case isAdmin = "is_admin"
    }

    var isAdminUser: Bool {
        isAdmin == 1
    }
}

// MARK: - Audiobooks Response
struct AudiobooksResponse: Codable {
    let audiobooks: [Audiobook]
    /// Books matching the query across all pages. Optional: older servers omit it.
    let total: Int?
}

// MARK: - Library Stats
/// `GET /api/audiobooks/meta/stats`
struct LibraryStats: Codable {
    let totalBooks: Int
    /// Seconds. A Double so a REAL-typed SUM from SQLite still decodes.
    let totalDuration: Double?
}

// MARK: - User Stats
struct UserStats: Codable {
    let totalListenTime: Int
    let booksStarted: Int
    let booksCompleted: Int
    let currentlyListening: Int
    let topAuthors: [AuthorListenStat]
    let topGenres: [GenreListenStat]
    let recentActivity: [RecentActivityItem]
    let activeDaysLast30: Int
    let currentStreak: Int
    let avgSessionLength: Float

    enum CodingKeys: String, CodingKey {
        case totalListenTime, booksStarted, booksCompleted, currentlyListening
        case topAuthors, topGenres, recentActivity
        case activeDaysLast30, currentStreak, avgSessionLength
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        totalListenTime = try container.decodeIfPresent(Int.self, forKey: .totalListenTime) ?? 0
        booksStarted = try container.decodeIfPresent(Int.self, forKey: .booksStarted) ?? 0
        booksCompleted = try container.decodeIfPresent(Int.self, forKey: .booksCompleted) ?? 0
        currentlyListening = try container.decodeIfPresent(Int.self, forKey: .currentlyListening) ?? 0
        topAuthors = try container.decodeIfPresent([AuthorListenStat].self, forKey: .topAuthors) ?? []
        topGenres = try container.decodeIfPresent([GenreListenStat].self, forKey: .topGenres) ?? []
        recentActivity = try container.decodeIfPresent([RecentActivityItem].self, forKey: .recentActivity) ?? []
        activeDaysLast30 = try container.decodeIfPresent(Int.self, forKey: .activeDaysLast30) ?? 0
        currentStreak = try container.decodeIfPresent(Int.self, forKey: .currentStreak) ?? 0
        avgSessionLength = try container.decodeIfPresent(Float.self, forKey: .avgSessionLength) ?? 0
    }
}

struct AuthorListenStat: Codable {
    let author: String
    let listenTime: Int
    let bookCount: Int

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        author = try container.decodeIfPresent(String.self, forKey: .author) ?? ""
        listenTime = try container.decodeIfPresent(Int.self, forKey: .listenTime) ?? 0
        bookCount = try container.decodeIfPresent(Int.self, forKey: .bookCount) ?? 0
    }
}

struct GenreListenStat: Codable {
    let genre: String
    let listenTime: Int
    let bookCount: Int

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        genre = try container.decodeIfPresent(String.self, forKey: .genre) ?? ""
        listenTime = try container.decodeIfPresent(Int.self, forKey: .listenTime) ?? 0
        bookCount = try container.decodeIfPresent(Int.self, forKey: .bookCount) ?? 0
    }
}

struct RecentActivityItem: Codable, Identifiable {
    let id: Int
    let title: String
    let author: String?
    let coverImage: String?
    let position: Int
    let duration: Int?
    let completed: Int
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, title, author, position, duration, completed
        case coverImage = "cover_image"
        case updatedAt = "updated_at"
    }
}

// MARK: - Genre Info
struct GenreInfo: Codable, Identifiable {
    var id: String { genre }
    let genre: String
    let count: Int
    let coverIds: [Int]
    let color: String?
    let icon: String?

    enum CodingKeys: String, CodingKey {
        case genre, count, color, icon
        case coverIds = "cover_ids"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        genre = try container.decode(String.self, forKey: .genre)
        count = try container.decodeIfPresent(Int.self, forKey: .count) ?? 0
        coverIds = try container.decodeIfPresent([Int].self, forKey: .coverIds) ?? []
        color = try container.decodeIfPresent(String.self, forKey: .color)
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
    }
}

// MARK: - Series Info
struct SeriesInfo: Codable, Identifiable {
    var id: String { series }
    let series: String
    let bookCount: Int
    let coverIds: [Int]
    let completedCount: Int?
    let averageRating: Float?
    let ratingCount: Int?

    enum CodingKeys: String, CodingKey {
        case series
        case bookCount = "book_count"
        case coverIds = "cover_ids"
        case completedCount = "completed_count"
        case averageRating = "average_rating"
        case ratingCount = "rating_count"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        series = try container.decode(String.self, forKey: .series)
        bookCount = try container.decodeIfPresent(Int.self, forKey: .bookCount) ?? 0
        // Server sends cover_ids as strings (from split), convert to Int
        let stringIds = try container.decodeIfPresent([String].self, forKey: .coverIds) ?? []
        coverIds = stringIds.compactMap { Int($0) }
        completedCount = try container.decodeIfPresent(Int.self, forKey: .completedCount)
        averageRating = try container.decodeIfPresent(Float.self, forKey: .averageRating)
        ratingCount = try container.decodeIfPresent(Int.self, forKey: .ratingCount)
    }
}

// MARK: - Author Info
struct AuthorInfo: Codable, Identifiable {
    var id: String { author }
    let author: String
    let bookCount: Int
    let coverIds: [Int]
    let completedCount: Int?

    enum CodingKeys: String, CodingKey {
        case author
        case bookCount = "book_count"
        case coverIds = "cover_ids"
        case completedCount = "completed_count"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        author = try container.decode(String.self, forKey: .author)
        bookCount = try container.decodeIfPresent(Int.self, forKey: .bookCount) ?? 0
        // Server sends cover_ids as strings (from split), convert to Int
        let stringIds = try container.decodeIfPresent([String].self, forKey: .coverIds) ?? []
        coverIds = stringIds.compactMap { Int($0) }
        completedCount = try container.decodeIfPresent(Int.self, forKey: .completedCount)
    }
}

// MARK: - Collection
struct Collection: Codable, Identifiable {
    let id: Int
    let name: String
    let description: String?
    let userId: Int
    let bookCount: Int?
    let firstCover: String?
    let bookIds: [Int]?
    let isPublic: Int?
    let isOwner: Int?
    /// The owner's setting: others may add books. Nil from older servers.
    let allowAdds: Int?
    /// Whether this person may add books. Nil from older servers.
    let canAdd: Int?
    let creatorUsername: String?
    let createdAt: String?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, description
        case userId = "user_id"
        case bookCount = "book_count"
        case firstCover = "first_cover"
        case bookIds = "book_ids"
        case isPublic = "is_public"
        case isOwner = "is_owner"
        case allowAdds = "allow_adds"
        case canAdd = "can_add"
        case creatorUsername = "creator_username"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

// MARK: - Wishlist
/// The server's one wishlist: plain lines of text for books people would like.
/// Not a collection, and never compared with the library.
struct Wishlist: Codable, Equatable {
    var name: String
    var isPublic: Bool
    /// An admin: may rename, publish, order and delete it, and change any line.
    let canManage: Bool
    var items: [WishlistItem]

    enum CodingKeys: String, CodingKey {
        case name, items
        case isPublic = "is_public"
        case canManage = "can_manage"
    }
}

struct WishlistItem: Codable, Identifiable, Equatable {
    let id: Int
    let text: String
    /// Display name of the person who added it; nil once their account is gone.
    let addedBy: String?
    let canEdit: Bool

    enum CodingKeys: String, CodingKey {
        case id, text
        case addedBy = "added_by"
        case canEdit = "can_edit"
    }
}

/// `GET /api/wishlist`. `wishlist` is nil when there is none, or when it is
/// private and this person is not an admin.
struct WishlistResponse: Codable, Equatable {
    var wishlist: Wishlist?
    let canCreate: Bool

    enum CodingKeys: String, CodingKey {
        case wishlist
        case canCreate = "can_create"
    }

    /// What an older server (404) amounts to: nothing to show, nothing to make.
    static let nothing = WishlistResponse(wishlist: nil, canCreate: false)
}

// MARK: - Favorite Response
struct FavoriteResponse: Codable {
    let success: Bool
    let isFavorite: Bool

    enum CodingKeys: String, CodingKey {
        case success
        case isFavorite = "is_favorite"
    }
}

// MARK: - Series Recap Response
struct SeriesRecapResponse: Codable {
    let recap: String
    let cached: Bool
    let cachedAt: String?
    let booksIncluded: [RecapBookInfo]

    enum CodingKeys: String, CodingKey {
        case recap, cached
        case cachedAt = "cached_at"
        case booksIncluded = "books_included"
    }
}

struct RecapBookInfo: Codable, Identifiable {
    let id: Int
    let title: String
    let position: Float?
}

// MARK: - Audiobook Recap (Catch Up)
struct AudiobookRecapResponse: Codable {
    let recap: String
    let cached: Bool?
    let cachedAt: String?
    let priorBooks: [RecapBookInfo]?
}

struct AiStatusResponse: Codable {
    let configured: Bool
}

struct PreviousBookStatusResponse: Codable {
    let previousBookCompleted: Bool
    let previousBook: PreviousBookInfo?

    enum CodingKeys: String, CodingKey {
        case previousBookCompleted = "previous_book_completed"
        case previousBook = "previous_book"
    }
}

struct PreviousBookInfo: Codable {
    let id: Int
    let title: String
    let seriesPosition: Float?

    enum CodingKeys: String, CodingKey {
        case id, title
        case seriesPosition = "series_position"
    }
}

// MARK: - Rating
struct UserRating: Codable {
    let id: Int
    let userId: Int
    let audiobookId: Int
    let rating: Int?
    let review: String?
    let createdAt: String?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, rating, review
        case userId = "user_id"
        case audiobookId = "audiobook_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct AverageRating: Codable {
    let average: Float?
    let count: Int
}

// MARK: - Review Item (all ratings for a book)
struct ReviewItem: Codable, Identifiable {
    let id: Int
    let userId: Int
    let audiobookId: Int
    let rating: Int?
    let review: String?
    let username: String?
    let displayName: String?
    let createdAt: String?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, rating, review, username
        case userId = "user_id"
        case audiobookId = "audiobook_id"
        case displayName = "display_name"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

// MARK: - Health Response
struct HealthResponse: Codable {
    let status: String
    let message: String
    let version: String?
}

// MARK: - Upload Response
struct UploadResponse: Codable {
    let message: String?
    let audiobook: Audiobook?
}

// MARK: - Collection Detail (single collection with books)
struct CollectionDetail: Codable, Identifiable {
    let id: Int
    let name: String
    let description: String?
    let userId: Int
    let isPublic: Int?
    let isOwner: Int?
    /// The owner's setting: others may add books. Nil from older servers.
    let allowAdds: Int?
    /// Whether this person may add books. Nil from older servers.
    let canAdd: Int?
    let creatorUsername: String?
    let createdAt: String?
    let updatedAt: String?
    let books: [Audiobook]

    enum CodingKeys: String, CodingKey {
        case id, name, description, books
        case userId = "user_id"
        case isPublic = "is_public"
        case isOwner = "is_owner"
        case allowAdds = "allow_adds"
        case canAdd = "can_add"
        case creatorUsername = "creator_username"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

extension CollectionDetail {
    var summary: Collection {
        Collection(id: id, name: name, description: description, userId: userId, bookCount: books.count,
                   firstCover: nil, bookIds: nil, isPublic: isPublic, isOwner: isOwner,
                   allowAdds: allowAdds, canAdd: canAdd, creatorUsername: creatorUsername, createdAt: createdAt, updatedAt: updatedAt)
    }
}

// MARK: - Collection for Book (checking which collections contain a book)
struct CollectionForBook: Codable, Identifiable {
    let id: Int
    let name: String
    let isPublic: Int?
    let userId: Int
    let creatorUsername: String?
    let containsBook: Int
    let isOwner: Int?
    let allowAdds: Int?
    let canAdd: Int?
    /// Whether this person may take the book out of this collection.
    let canRemove: Int?

    enum CodingKeys: String, CodingKey {
        case id, name
        case isPublic = "is_public"
        case userId = "user_id"
        case creatorUsername = "creator_username"
        case containsBook = "contains_book"
        case isOwner = "is_owner"
        case allowAdds = "allow_adds"
        case canAdd = "can_add"
        case canRemove = "can_remove"
    }

    var isInCollection: Bool {
        containsBook == 1
    }
}

// MARK: - Who may change a collection

/// A line of the "Add to Collection" list.
struct CollectionChoice: Identifiable {
    let collection: Collection
    let containsBook: Bool
    /// False for a book this person may not take out again.
    let canChange: Bool

    var id: Int { collection.id }
}

enum CollectionAccess {
    /// What the server allows. An older server does not say: then the owner
    /// and admins may change a collection, and nobody else.
    static func isAllowed(_ flag: Int?, isOwner: Int?, isAdmin: Bool) -> Bool {
        flag.map { $0 == 1 } ?? (isOwner == 1 || isAdmin)
    }

    /// The collections this person can add the book to, and those it is in.
    static func choices(_ collections: [Collection], forBook: [CollectionForBook], isAdmin: Bool) -> [CollectionChoice] {
        collections.compactMap { collection in
            if let entry = forBook.first(where: { $0.id == collection.id }), entry.isInCollection {
                let canRemove = isAllowed(entry.canRemove, isOwner: entry.isOwner ?? collection.isOwner, isAdmin: isAdmin)
                return CollectionChoice(collection: collection, containsBook: true, canChange: canRemove)
            }
            guard isAllowed(collection.canAdd, isOwner: collection.isOwner, isAdmin: isAdmin) else { return nil }
            return CollectionChoice(collection: collection, containsBook: false, canChange: true)
        }
    }

    /// Nil for a private collection, and when an older server does not say.
    static func label(isPublic: Int?, allowAdds: Int?) -> String? {
        guard isPublic == 1, let allowAdds else { return nil }
        return allowAdds == 1 ? "Public · anyone can add" : "Public · read only"
    }
}

/// What is filled in to make a collection, or to change `stored`.
struct CollectionForm {
    var name: String
    var description: String
    var isPublic: Bool
    /// On for a collection that is only now made public.
    var allowAdds: Bool
    private let stored: CollectionDetail?

    init(editing stored: CollectionDetail? = nil) {
        self.stored = stored
        name = stored?.name ?? ""
        description = stored?.description ?? ""
        isPublic = stored?.isPublic == 1
        allowAdds = stored?.isPublic == 1 ? stored?.allowAdds == 1 : true
    }

    /// An emptied description is sent empty; one that never was is left out.
    var descriptionToSend: String? {
        description.isEmpty && stored?.description == nil ? nil : description
    }

    /// The switch is hidden while the collection is private: nothing changes then.
    var allowAddsToSend: Bool? {
        isPublic ? allowAdds : stored?.allowAdds.map { $0 == 1 }
    }
}

// MARK: - Admin User
struct AdminUser: Decodable, Identifiable {
    let id: Int
    let username: String
    let email: String?
    let displayName: String?
    let isAdmin: Int
    let createdAt: String?
    let isDisabled: Int?
    /// Server 0.16.5+, SQLite UTC timestamps; see `ListeningActivity`.
    let lastLoginAt: String?
    let lastListenedAt: String?
    let lastListenedTitle: String?
    /// False when the server predates activity tracking (fields absent, not
    /// null), so the UI shows nothing instead of "No listening yet".
    let reportsActivity: Bool

    enum CodingKeys: String, CodingKey {
        case id, username, email
        case displayName = "display_name"
        case isAdmin = "is_admin"
        case createdAt = "created_at"
        case isDisabled = "is_disabled"
        case lastLoginAt = "last_login_at"
        case lastListenedAt = "last_listened_at"
        case lastListenedTitle = "last_listened_title"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        username = try c.decode(String.self, forKey: .username)
        email = try c.decodeIfPresent(String.self, forKey: .email)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        isAdmin = try c.decode(Int.self, forKey: .isAdmin)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        isDisabled = try c.decodeIfPresent(Int.self, forKey: .isDisabled)
        lastLoginAt = try c.decodeIfPresent(String.self, forKey: .lastLoginAt)
        lastListenedAt = try c.decodeIfPresent(String.self, forKey: .lastListenedAt)
        lastListenedTitle = try c.decodeIfPresent(String.self, forKey: .lastListenedTitle)
        reportsActivity = c.contains(.lastListenedAt)
    }

    var isAdminUser: Bool {
        isAdmin == 1
    }

    var isAccountDisabled: Bool {
        isDisabled == 1
    }
}

// MARK: - Notification
struct NotificationItem: Codable, Identifiable {
    let id: Int
    let type: String
    let title: String
    let message: String
    let metadata: String?
    let createdAt: String
    /// Mutable so the UI can flip a notification to read locally without
    /// re-fetching the whole list.
    var isRead: Int

    enum CodingKeys: String, CodingKey {
        case id, type, title, message, metadata
        case createdAt = "created_at"
        case isRead = "is_read"
    }

    var isUnread: Bool {
        isRead == 0
    }

    var target: NotificationTarget? {
        NotificationTarget(type: type, metadata: metadata)
    }
}

/// Where a tap on a notification leads.
enum NotificationTarget: Equatable {
    case wishlist
    case book(id: Int)
    case collection(id: Int)

    /// The kind of a notification about new lines on the server's wishlist.
    static let wishlistAdded = "wishlist_added"

    /// Nil for a kind this app does not know, or one that leads nowhere.
    init?(type: String, metadata: String?) {
        let ids = (try? JSONSerialization.jsonObject(with: Data((metadata ?? "").utf8))) as? [String: Any]
        if type == Self.wishlistAdded {
            self = .wishlist
        } else if let id = ids?["audiobook_id"] as? Int, id > 0 {
            self = .book(id: id)
        } else if let id = ids?["collection_id"] as? Int, id > 0 {
            self = .collection(id: id)
        } else {
            return nil
        }
    }
}

struct UnreadCount: Codable {
    let count: Int
}

// MARK: - Scan Response
struct ScanResponse: Codable {
    let message: String
    let newBooks: Int?
    let totalBooks: Int?

    enum CodingKeys: String, CodingKey {
        case message
        case newBooks = "new_books"
        case totalBooks = "total_books"
    }
}

// MARK: - Admin Metadata Models

struct AudiobookUpdateRequest: Codable {
    var title: String?
    var subtitle: String?
    var author: String?
    var narrator: String?
    var description: String?
    var genre: String?
    var tags: String?
    var series: String?
    var seriesPosition: Float?
    var publishedYear: Int?
    var copyrightYear: Int?
    var publisher: String?
    var isbn: String?
    var asin: String?
    var language: String?
    var rating: Float?
    var abridged: Bool?
    var coverUrl: String?

    enum CodingKeys: String, CodingKey {
        case title, subtitle, author, narrator, description, genre, tags
        case series, publisher, isbn, asin, language, rating, abridged
        case seriesPosition = "series_position"
        case publishedYear = "published_year"
        case copyrightYear = "copyright_year"
        case coverUrl = "cover_url"
    }
}

struct MetadataSearchResult: Codable, Identifiable {
    /// Stable identity assigned once at decode: asin → isbn → title fallback
    /// chain, with a one-time UUID only when all three are missing. Not in
    /// CodingKeys, so it is never encoded or expected in server JSON.
    let id: String
    let title: String?
    let subtitle: String?
    let author: String?
    let narrator: String?
    let description: String?
    let genre: String?
    let series: String?
    let seriesPosition: Float?
    let publishedYear: Int?
    let publisher: String?
    let isbn: String?
    let asin: String?
    let language: String?
    let image: String?
    let source: String?
    let hasChapters: Bool?

    enum CodingKeys: String, CodingKey {
        case title, subtitle, author, narrator, description, genre
        case series, publisher, isbn, asin, language, image, source
        case seriesPosition = "series_position"
        case publishedYear = "published_year"
        case hasChapters = "has_chapters"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        author = try container.decodeIfPresent(String.self, forKey: .author)
        narrator = try container.decodeIfPresent(String.self, forKey: .narrator)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        genre = try container.decodeIfPresent(String.self, forKey: .genre)
        series = try container.decodeIfPresent(String.self, forKey: .series)
        publisher = try container.decodeIfPresent(String.self, forKey: .publisher)
        isbn = try container.decodeIfPresent(String.self, forKey: .isbn)
        asin = try container.decodeIfPresent(String.self, forKey: .asin)
        language = try container.decodeIfPresent(String.self, forKey: .language)
        image = try container.decodeIfPresent(String.self, forKey: .image)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        hasChapters = try container.decodeIfPresent(Bool.self, forKey: .hasChapters)
        publishedYear = try container.decodeIfPresent(Int.self, forKey: .publishedYear)
        // seriesPosition can be String or Float from server
        if let floatVal = try? container.decodeIfPresent(Float.self, forKey: .seriesPosition) {
            seriesPosition = floatVal
        } else if let strVal = try? container.decodeIfPresent(String.self, forKey: .seriesPosition) {
            seriesPosition = Float(strVal)
        } else {
            seriesPosition = nil
        }
        id = asin ?? isbn ?? title ?? UUID().uuidString
    }
}

struct MetadataSearchResponse: Codable {
    let results: [MetadataSearchResult]
}

struct FetchChaptersRequest: Codable {
    let asin: String
}

struct FetchChaptersResponse: Codable {
    let message: String
    let chapterCount: Int?
}

extension Chapter {
    /// The chapter's own title, or nil when it has none.
    var ownTitle: String? {
        title.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
}

extension [Chapter] {
    /// The title of one of these chapters, or "Chapter" and its place in the
    /// book when it has none.
    func title(of chapter: Chapter) -> String {
        chapter.ownTitle ?? "Chapter \(firstIndex { $0.id == chapter.id }.map { $0 + 1 } ?? chapter.chapterNumber)"
    }
}

struct ChapterUpdate: Codable {
    let id: Int
    let title: String
}

struct ChapterUpdateRequest: Codable {
    let chapters: [ChapterUpdate]
}

struct EmbedMetadataResponse: Codable {
    let message: String
    let backup: String?
}

struct RefreshMetadataResponse: Codable {
    let message: String
    let audiobook: Audiobook
}

struct ConvertResponse: Codable {
    let jobId: String?
    let status: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case jobId = "jobId"
        case status, error
    }
}

struct ConversionStatusResponse: Codable {
    let status: String?
    let progress: Int?
    let message: String?
    let error: String?
}
