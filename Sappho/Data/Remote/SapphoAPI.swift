import Foundation

enum APIError: Error, LocalizedError {
    case invalidURL
    case notAuthenticated
    case invalidResponse
    /// `code` is the server's machine-readable error code (`"code"` in the
    /// body, e.g. `REMOTE_UNAVAILABLE`), when it sends one.
    case httpError(statusCode: Int, message: String?, code: String? = nil)
    case decodingError(Error)
    case networkError(Error)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid URL"
        case .notAuthenticated:
            return "Not authenticated"
        case .invalidResponse:
            return "Invalid server response"
        case .httpError(let code, let message, let serverCode):
            if let friendly = LinkedServerPolicy.message(forErrorCode: serverCode) {
                return friendly
            }
            return message ?? "HTTP error \(code)"
        case .decodingError(let error):
            return "Failed to decode response: \(error.localizedDescription)"
        case .networkError(let error):
            return "Network error: \(error.localizedDescription)"
        }
    }
}

/// Serializes token refreshes so that N concurrent 401s trigger only ONE
/// call to /api/auth/refresh. Late arrivals await the in-flight refresh and
/// share its result instead of each burning a rotation (which would trip the
/// backend's reuse detection and kill the whole token family). One per refresh
/// token, so that nobody waits for the refresh of another sign-in.
private actor TokenRefreshCoordinator {
    private var inFlight: [String: Task<Void, Error>] = [:]

    func refresh(_ refreshToken: String, _ operation: @escaping () async throws -> Void) async throws {
        if let task = inFlight[refreshToken] {
            return try await task.value
        }
        let task = Task { try await operation() }
        inFlight[refreshToken] = task
        defer { inFlight[refreshToken] = nil }
        try await task.value
    }
}

@Observable
class SapphoAPI {
    private let authRepository: AuthRepository
    private let session: URLSession
    private let decoder: JSONDecoder
    private let refreshCoordinator = TokenRefreshCoordinator()

    init(authRepository: AuthRepository, session: URLSession = .shared) {
        self.authRepository = authRepository
        self.session = session
        self.decoder = JSONDecoder()
    }

    // MARK: - Token Refresh

    /// Attempt a single-flight token refresh. Returns true if a fresh access
    /// token was obtained (and stored), false if the refresh failed.
    private func attemptRefresh() async -> Bool {
        do {
            guard let current = await authRepository.session else { return false }
            try await refresh(current)
            return true
        } catch {
            return false
        }
    }

    private func refresh(_ signIn: AuthRepository.Session) async throws {
        guard let refreshToken = signIn.refreshToken else { throw APIError.notAuthenticated }
        try await refreshCoordinator.refresh(refreshToken) { [weak self] in
            guard let self else { throw APIError.notAuthenticated }
            try await self.performRefresh(at: signIn.serverURL, refreshToken: refreshToken)
        }
    }

    /// POST /api/auth/refresh. Rotates both tokens on success, for the sign-in
    /// it was made for only. Deliberately does NOT go through `request()`, so a
    /// 401 here can never recurse back into the refresh path.
    private func performRefresh(at baseURL: URL, refreshToken: String) async throws {
        guard let url = URLComponents(url: baseURL.appendingPathComponent("api/auth/refresh"), resolvingAgainstBaseURL: true)?.url else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        ClientInfo.apply(to: &request)
        request.httpBody = try JSONEncoder().encode(RefreshRequest(refreshToken: refreshToken))

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.networkError(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }

        guard 200..<300 ~= httpResponse.statusCode else {
            throw APIError.httpError(statusCode: httpResponse.statusCode, message: "Refresh failed")
        }

        let refreshed = try decoder.decode(RefreshResponse.self, from: data)
        try await MainActor.run {
            // Signed out while the server was answering: the new tokens are
            // for a session that is over, or for somebody else's.
            guard authRepository.refreshToken == refreshToken, authRepository.serverURL == baseURL else {
                throw APIError.notAuthenticated
            }
            authRepository.updateTokens(token: refreshed.token, refreshToken: refreshed.refreshToken)
        }
    }

    private struct RefreshRequest: Encodable {
        let refreshToken: String
    }

    // MARK: - Base Request Methods

    private func request<T: Decodable>(
        _ endpoint: String,
        method: String = "GET",
        body: Encodable? = nil,
        queryItems: [URLQueryItem]? = nil,
        isRetry: Bool = false
    ) async throws -> T {
        guard let baseURL = authRepository.serverURL else {
            throw APIError.notAuthenticated
        }

        var urlComponents = URLComponents(url: baseURL.appendingPathComponent(endpoint), resolvingAgainstBaseURL: true)
        urlComponents?.queryItems = queryItems?.filter { $0.value != nil }

        guard let url = urlComponents?.url else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        ClientInfo.apply(to: &request)

        if let token = authRepository.token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        if let body = body {
            request.httpBody = try JSONEncoder().encode(body)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.networkError(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }

        // A 401 on an expired access token: try refreshing once, then replay
        // the original request. Only 401 (not 403) is refreshable, and only if
        // we actually hold a refresh token and haven't already retried.
        if httpResponse.statusCode == 401, !isRetry, authRepository.refreshToken != nil {
            if await attemptRefresh() {
                return try await self.request(endpoint, method: method, body: body, queryItems: queryItems, isRetry: true)
            }
            await MainActor.run { authRepository.clearToken() }
            throw APIError.httpError(statusCode: 401, message: "Session expired. Please log in again.")
        }

        try await checkStatus(httpResponse, data: data, retriedWithFreshToken: isRetry)

        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            #if DEBUG
            if let json = String(data: data, encoding: .utf8) {
                print("Decoding error for \(T.self):")
                print("Response: \(json.prefix(500))")
                print("Error: \(error)")
            }
            #endif
            throw APIError.decodingError(error)
        }
    }

    private func requestVoid(
        _ endpoint: String,
        method: String = "GET",
        body: Encodable? = nil,
        isRetry: Bool = false
    ) async throws {
        guard let baseURL = authRepository.serverURL else {
            throw APIError.notAuthenticated
        }

        // Match request<T>: appendingPathComponent preserves any subpath in the
        // server URL (e.g. https://host/sappho), whereas URL(string:relativeTo:)
        // resolves relative to the host root and drops it (RFC 3986).
        let url = baseURL.appendingPathComponent(endpoint)

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        ClientInfo.apply(to: &request)

        if let token = authRepository.token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        if let body = body {
            request.httpBody = try JSONEncoder().encode(body)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.networkError(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }

        // See request<T>: refresh once on a 401, then replay.
        if httpResponse.statusCode == 401, !isRetry, authRepository.refreshToken != nil {
            if await attemptRefresh() {
                return try await self.requestVoid(endpoint, method: method, body: body, isRetry: true)
            }
            await MainActor.run { authRepository.clearToken() }
            throw APIError.httpError(statusCode: 401, message: "Session expired. Please log in again.")
        }

        try await checkStatus(httpResponse, data: data, retriedWithFreshToken: isRetry)
    }

    /// Non-2xx handling shared by every authenticated request.
    ///
    /// Only a 401 that a fresh token could not have caused ends the session.
    /// A 403 never does: the server sends it for a VALID token that a policy
    /// forbids (admin-only routes, SSO password changes, must_change_password),
    /// and clearing the token on it trapped must-change-password users in a
    /// login loop. A must_change_password 403 instead raises the flag that
    /// shows the change-password screen.
    private func checkStatus(_ httpResponse: HTTPURLResponse, data: Data, retriedWithFreshToken: Bool) async throws {
        let status = httpResponse.statusCode
        guard !(200..<300 ~= status) else { return }

        if AuthFailurePolicy.shouldClearSession(statusCode: status, retriedWithFreshToken: retriedWithFreshToken) {
            await MainActor.run { authRepository.clearToken() }
            throw APIError.httpError(statusCode: status, message: "Session expired. Please log in again.")
        }

        if AuthFailurePolicy.isPasswordChangeRequired(statusCode: status, body: data) {
            await MainActor.run { authRepository.setMustChangePassword(true) }
        }

        let body = try? JSONDecoder().decode(ErrorResponse.self, from: data)
        throw APIError.httpError(statusCode: status, message: body?.displayMessage, code: body?.code)
    }

    /// Reports byte-level upload progress for a single URLSession task.
    /// Attached per-task via `URLSession.upload(for:from:delegate:)` so the
    /// shared session's configuration (and MockURLProtocol in tests) is reused.
    private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate {
        private let onProgress: @MainActor (Double) -> Void

        init(onProgress: @escaping @MainActor (Double) -> Void) {
            self.onProgress = onProgress
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didSendBodyData bytesSent: Int64,
            totalBytesSent: Int64,
            totalBytesExpectedToSend: Int64
        ) {
            guard totalBytesExpectedToSend > 0 else { return }
            let fraction = min(1.0, Double(totalBytesSent) / Double(totalBytesExpectedToSend))
            Task { @MainActor [onProgress] in
                onProgress(fraction)
            }
        }
    }

    /// Shared primitive for authorized multipart uploads. Mirrors `request<T>`
    /// semantics exactly: a 401 (never 403) triggers a single-flight token
    /// refresh and replays the upload once at most. Reports real byte-level
    /// progress via a task-specific delegate when `onProgress` is provided.
    private func authorizedUpload(
        endpoint: String,
        contentType: String,
        body: Data,
        onProgress: (@MainActor (Double) -> Void)? = nil,
        isRetry: Bool = false
    ) async throws -> Data {
        guard let baseURL = authRepository.serverURL else {
            throw APIError.notAuthenticated
        }

        // appendingPathComponent preserves any subpath in the server URL
        // (URL(string:relativeTo:) would drop it — see requestVoid).
        let url = baseURL.appendingPathComponent(endpoint)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        ClientInfo.apply(to: &request)

        if let token = authRepository.token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let delegate = onProgress.map { UploadProgressDelegate(onProgress: $0) }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.upload(for: request, from: body, delegate: delegate)
        } catch {
            throw APIError.networkError(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }

        // See request<T>: refresh once on a 401, then replay.
        if httpResponse.statusCode == 401, !isRetry, authRepository.refreshToken != nil {
            if await attemptRefresh() {
                return try await authorizedUpload(
                    endpoint: endpoint,
                    contentType: contentType,
                    body: body,
                    onProgress: onProgress,
                    isRetry: true
                )
            }
            await MainActor.run { authRepository.clearToken() }
            throw APIError.httpError(statusCode: 401, message: "Session expired. Please log in again.")
        }

        try await checkStatus(httpResponse, data: data, retriedWithFreshToken: isRetry)

        return data
    }

    // MARK: - Authentication

    func login(serverURL: URL, username: String, password: String) async throws -> AuthResponse {
        let urlComponents = URLComponents(url: serverURL.appendingPathComponent("api/auth/login"), resolvingAgainstBaseURL: true)

        guard let url = urlComponents?.url else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        ClientInfo.apply(to: &request)

        let credentials = LoginRequest(username: username, password: password)
        request.httpBody = try JSONEncoder().encode(credentials)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.networkError(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }

        guard 200..<300 ~= httpResponse.statusCode else {
            let message = try? JSONDecoder().decode(ErrorResponse.self, from: data).displayMessage
            throw APIError.httpError(statusCode: httpResponse.statusCode, message: message)
        }

        return try decoder.decode(AuthResponse.self, from: data)
    }

    // MARK: - Audiobooks

    /// `source`: `SourceFilter.queryValue` (nil = all; older servers ignore it).
    func getAudiobooks(search: String? = nil, status: String? = nil, sort: String? = nil, limit: Int? = nil, source: String? = nil) async throws -> [Audiobook] {
        var queryItems: [URLQueryItem] = []
        if let search { queryItems.append(URLQueryItem(name: "search", value: search)) }
        if let status { queryItems.append(URLQueryItem(name: "status", value: status)) }
        if let sort { queryItems.append(URLQueryItem(name: "sort", value: sort)) }
        if let limit { queryItems.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let source { queryItems.append(URLQueryItem(name: "source", value: source)) }

        let response: AudiobooksResponse = try await request("api/audiobooks", queryItems: queryItems.isEmpty ? nil : queryItems)
        return response.audiobooks
    }

    /// Books per request when paging the whole library. The server clamps
    /// `limit` to 2000, so a single `limit: 10000` request silently stops at
    /// 2000 books; the web client pages in 1000s too.
    static let audiobookPageSize = 1000

    /// The entire library (optionally one source), fetched page by page.
    /// `source`: `SourceFilter.queryValue` (nil = all).
    func getAllAudiobooks(source: String? = nil) async throws -> [Audiobook] {
        try await getAllAudiobookPages(filter: source.map { [URLQueryItem(name: "source", value: $0)] } ?? [])
    }

    /// Pages `GET /api/audiobooks` with `limit`/`offset` until the server has
    /// nothing more: an empty page, the reported `total` reached, or (servers
    /// that send no `total`) a short page. Books are de-duplicated by id, and a
    /// page that adds nothing new ends the loop, so a server that ignores
    /// `offset` cannot spin it forever.
    private func getAllAudiobookPages(filter: [URLQueryItem]) async throws -> [Audiobook] {
        let pageSize = Self.audiobookPageSize
        var books: [Audiobook] = []
        var seen = Set<Int>()
        var offset = 0

        while true {
            let page: AudiobooksResponse = try await request("api/audiobooks", queryItems: filter + [
                URLQueryItem(name: "limit", value: String(pageSize)),
                URLQueryItem(name: "offset", value: String(offset))
            ])
            if page.audiobooks.isEmpty { break }

            var added = 0
            for book in page.audiobooks where seen.insert(book.id).inserted {
                books.append(book)
                added += 1
            }
            offset += page.audiobooks.count

            if added == 0 { break }
            if let total = page.total {
                if offset >= total { break }
            } else if page.audiobooks.count < pageSize {
                break
            }
        }
        return books
    }

    /// Library totals (`GET /api/audiobooks/meta/stats`; older servers 404).
    func getLibraryStats(source: String? = nil) async throws -> LibraryStats {
        try await request("api/audiobooks/meta/stats", queryItems: source.map { [URLQueryItem(name: "source", value: $0)] })
    }

    /// How many books the library holds. Uses the stats endpoint; servers
    /// without it get a one-book page and its `total` instead of the whole list.
    func getLibraryBookCount(source: String? = nil) async throws -> Int {
        if let stats = try? await getLibraryStats(source: source) {
            return stats.totalBooks
        }
        var queryItems = [URLQueryItem(name: "limit", value: "1")]
        if let source { queryItems.append(URLQueryItem(name: "source", value: source)) }
        let page: AudiobooksResponse = try await request("api/audiobooks", queryItems: queryItems)
        if let total = page.total { return total }
        return try await getAllAudiobooks(source: source).count
    }

    func getAudiobook(id: Int) async throws -> Audiobook {
        try await request("api/audiobooks/\(id)")
    }

    func getRecentlyAdded(limit: Int = 10) async throws -> [Audiobook] {
        // Returns array directly, not wrapped in { audiobooks: [...] }
        try await request("api/audiobooks/meta/recent", queryItems: [URLQueryItem(name: "limit", value: String(limit))])
    }

    func getInProgress(limit: Int = 10) async throws -> [Audiobook] {
        // Returns array directly, not wrapped in { audiobooks: [...] }
        try await request("api/audiobooks/meta/in-progress", queryItems: [URLQueryItem(name: "limit", value: String(limit))])
    }

    func getFinished(limit: Int = 10) async throws -> [Audiobook] {
        // Returns array directly, not wrapped in { audiobooks: [...] }
        try await request("api/audiobooks/meta/finished", queryItems: [URLQueryItem(name: "limit", value: String(limit))])
    }

    /// Omitting `limit` lets the server apply the user's own Up Next setting,
    /// which is what the web client does. Passing one overrides it -- only do
    /// that where a fixed count is genuinely required.
    func getUpNext(limit: Int? = nil) async throws -> [Audiobook] {
        // Returns array directly, not wrapped in { audiobooks: [...] }
        let queryItems = limit.map { [URLQueryItem(name: "limit", value: String($0))] } ?? []
        return try await request("api/audiobooks/meta/up-next", queryItems: queryItems)
    }

    /// The enabled linked servers (`GET /api/linked-servers/sources`), for
    /// the Source filter. Servers older than 0.16 have no such route: a 404
    /// there means "no linked servers", not an error.
    func getLinkedSources() async throws -> [LinkedSource] {
        do {
            return try await request("api/linked-servers/sources")
        } catch APIError.httpError(statusCode: 404, _, _) {
            return []
        }
    }

    func getGenres() async throws -> [GenreInfo] {
        try await request("api/audiobooks/meta/genres")
    }

    func getSeries() async throws -> [SeriesInfo] {
        try await request("api/audiobooks/meta/series")
    }

    func getAuthors() async throws -> [AuthorInfo] {
        try await request("api/audiobooks/meta/authors")
    }

    func getAudiobooksByGenre(_ genre: String) async throws -> [Audiobook] {
        // Without a limit the server returns only its default 50.
        try await getAllAudiobookPages(filter: [URLQueryItem(name: "genre", value: genre)])
    }

    func getAudiobooksBySeries(_ series: String) async throws -> [Audiobook] {
        // Without a limit the server returns only its default 50.
        try await getAllAudiobookPages(filter: [URLQueryItem(name: "series", value: series)])
    }

    func getAudiobooksByAuthor(_ author: String) async throws -> [Audiobook] {
        // Without a limit the server returns only its default 50.
        try await getAllAudiobookPages(filter: [URLQueryItem(name: "author", value: author)])
    }

    // MARK: - Progress

    /// `isReplay` marks an update captured earlier (the offline queue). The
    /// server then applies it only if it moves the position forward, so a
    /// phone reconnecting hours later cannot erase listening done elsewhere.
    func updateProgress(audiobookId: Int, position: Int, completed: Int = 0, state: String = "playing", isReplay: Bool = false) async throws {
        let body = ProgressUpdateRequest(position: position, completed: completed, state: state, isReplay: isReplay ? true : nil)
        try await requestVoid("api/audiobooks/\(audiobookId)/progress", method: "POST", body: body)
    }

    func clearProgress(audiobookId: Int) async throws {
        try await requestVoid("api/audiobooks/\(audiobookId)/progress", method: "DELETE")
    }

    func markFinished(audiobookId: Int) async throws {
        let body = ProgressUpdateRequest(position: 0, completed: 1, state: "stopped", isReplay: nil)
        try await requestVoid("api/audiobooks/\(audiobookId)/progress", method: "POST", body: body)
    }

    // MARK: - Chapters

    func getChapters(audiobookId: Int) async throws -> [Chapter] {
        try await request("api/audiobooks/\(audiobookId)/chapters")
    }

    // MARK: - Listening Sessions

    func getListeningSessions(audiobookId: Int, limit: Int = 50) async throws -> [ListeningSession] {
        let response: ListeningSessionsResponse = try await request(
            "api/audiobooks/\(audiobookId)/sessions",
            queryItems: [URLQueryItem(name: "limit", value: String(limit))]
        )
        return response.sessions
    }

    // MARK: - Favorites

    func getFavorites(sort: String = "custom") async throws -> [Audiobook] {
        try await request("api/audiobooks/favorites", queryItems: [
            URLQueryItem(name: "sort", value: sort)
        ])
    }

    func toggleFavorite(audiobookId: Int) async throws -> FavoriteResponse {
        try await request("api/audiobooks/\(audiobookId)/favorite/toggle", method: "POST")
    }

    func removeFavorite(audiobookId: Int) async throws {
        try await requestVoid("api/audiobooks/\(audiobookId)/favorite", method: "DELETE")
    }

    func reorderFavorites(order: [Int]) async throws {
        try await requestVoid("api/audiobooks/favorites/reorder", method: "PUT", body: ["order": order])
    }

    // MARK: - Collections

    func getCollections() async throws -> [Collection] {
        try await request("api/collections")
    }

    func getCollection(id: Int) async throws -> CollectionDetail {
        try await request("api/collections/\(id)")
    }

    func createCollection(name: String, description: String? = nil, isPublic: Bool = false) async throws -> Collection {
        let body = CreateCollectionRequest(name: name, description: description, isPublic: isPublic)
        return try await request("api/collections", method: "POST", body: body)
    }

    func deleteCollection(id: Int) async throws {
        try await requestVoid("api/collections/\(id)", method: "DELETE")
    }

    func addToCollection(collectionId: Int, audiobookId: Int) async throws {
        let body = AddToCollectionRequest(audiobookId: audiobookId)
        try await requestVoid("api/collections/\(collectionId)/items", method: "POST", body: body)
    }

    func removeFromCollection(collectionId: Int, audiobookId: Int) async throws {
        try await requestVoid("api/collections/\(collectionId)/items/\(audiobookId)", method: "DELETE")
    }

    func getCollectionsForBook(audiobookId: Int) async throws -> [CollectionForBook] {
        try await request("api/collections/for-book/\(audiobookId)")
    }

    // MARK: - Wishlist

    /// Older servers have no wishlist and answer 404.
    func getWishlist() async throws -> WishlistResponse {
        do {
            return try await request("api/wishlist")
        } catch APIError.httpError(statusCode: 404, _, _) {
            return .nothing
        }
    }

    func createWishlist(name: String, isPublic: Bool) async throws -> WishlistResponse {
        try await request("api/wishlist", method: "POST", body: WishlistSettingsRequest(name: name, isPublic: isPublic))
    }

    /// Only the values given are sent, so the others keep what the server has.
    func updateWishlist(name: String? = nil, isPublic: Bool? = nil) async throws -> WishlistResponse {
        try await request("api/wishlist", method: "PUT", body: WishlistSettingsRequest(name: name, isPublic: isPublic))
    }

    func deleteWishlist() async throws {
        try await requestVoid("api/wishlist", method: "DELETE")
    }

    func reorderWishlist(itemIds: [Int]) async throws {
        try await requestVoid("api/wishlist/order", method: "PUT", body: WishlistOrderRequest(order: itemIds))
    }

    func addWishlistItem(text: String) async throws -> WishlistItem {
        try await request("api/wishlist/items", method: "POST", body: WishlistItemRequest(text: text))
    }

    func updateWishlistItem(id: Int, text: String) async throws -> WishlistItem {
        try await request("api/wishlist/items/\(id)", method: "PUT", body: WishlistItemRequest(text: text))
    }

    func removeWishlistItem(id: Int) async throws {
        try await requestVoid("api/wishlist/items/\(id)", method: "DELETE")
    }

    // MARK: - Profile

    func getProfile() async throws -> User {
        try await request("api/profile")
    }

    func getProfileStats() async throws -> UserStats {
        try await request("api/profile/stats")
    }

    /// The listener's year (`GET /api/profile/wrap`, server 0.17.9+; older
    /// servers 404). `tz` is an IANA zone for day/hour bucketing; `year` nil
    /// lets the server pick (the previous year in January).
    func fetchWrap(year: Int? = nil, tz: String) async throws -> Wrap {
        var query = [URLQueryItem(name: "tz", value: tz)]
        if let year { query.append(URLQueryItem(name: "year", value: String(year))) }
        return try await request("api/profile/wrap", queryItems: query)
    }

    func updateProfile(displayName: String?, email: String?) async throws -> User {
        let body = ProfileUpdateRequest(displayName: displayName, email: email)
        return try await request("api/profile", method: "PUT", body: body)
    }

    func updatePassword(currentPassword: String, newPassword: String) async throws {
        let body = PasswordUpdateRequest(currentPassword: currentPassword, newPassword: newPassword)
        try await requestVoid("api/profile/password", method: "PUT", body: body)
    }

    func uploadAvatar(imageData: Data) async throws {
        let boundary = UUID().uuidString

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8) ?? Data())
        body.append("Content-Disposition: form-data; name=\"avatar\"; filename=\"avatar.jpg\"\r\n".data(using: .utf8) ?? Data())
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8) ?? Data())
        body.append(imageData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8) ?? Data())

        _ = try await authorizedUpload(
            endpoint: "api/profile/avatar",
            contentType: "multipart/form-data; boundary=\(boundary)",
            body: body
        )
    }

    func deleteAvatar() async throws {
        try await requestVoid("api/profile/avatar", method: "DELETE")
    }

    // MARK: - Ratings

    func getUserRating(audiobookId: Int) async throws -> UserRating? {
        try await request("api/ratings/audiobook/\(audiobookId)")
    }

    func getAverageRating(audiobookId: Int) async throws -> AverageRating {
        try await request("api/ratings/audiobook/\(audiobookId)/average")
    }

    func setRating(audiobookId: Int, rating: Int?, review: String? = nil) async throws -> UserRating {
        let body = RatingRequest(rating: rating, review: review)
        return try await request("api/ratings/audiobook/\(audiobookId)", method: "POST", body: body)
    }

    func getAllRatings(audiobookId: Int) async throws -> [ReviewItem] {
        try await request("api/ratings/audiobook/\(audiobookId)/all")
    }

    // MARK: - Notifications

    func getNotifications(limit: Int = 50) async throws -> [NotificationItem] {
        try await request("api/notifications", queryItems: [
            URLQueryItem(name: "limit", value: String(limit))
        ])
    }

    /// The bell for a check in the background, where nobody is waiting. It
    /// stays with the account it started with: when that is not the one signed
    /// in any more, it throws `notAuthenticated` and sends nothing further. An
    /// expired token is renewed, but when the server refuses that, this only
    /// throws a 401: the session stays as it is and nobody is signed out. The
    /// app finds out when it is used.
    func checkNotifications(limit: Int, account: String) async throws -> [NotificationItem] {
        func signIn() async throws -> AuthRepository.Session {
            guard let current = await authRepository.session, current.accountKey == account else {
                throw APIError.notAuthenticated
            }
            return current
        }

        func attempt(_ signIn: AuthRepository.Session) async throws -> (status: Int, data: Data) {
            var components = URLComponents(
                url: signIn.serverURL.appendingPathComponent("api/notifications"), resolvingAgainstBaseURL: true
            )
            components?.queryItems = [URLQueryItem(name: "limit", value: String(limit))]
            guard let url = components?.url else { throw APIError.invalidURL }
            var request = URLRequest(url: url, timeoutInterval: 15)
            ClientInfo.apply(to: &request)
            request.setValue("Bearer \(signIn.token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            return (response.statusCode, data)
        }

        var (status, data) = try await attempt(try await signIn())
        let expired = try await signIn()
        if status == 401, expired.refreshToken != nil {
            // Throws the server's refusal, or that it could not be reached.
            try await refresh(expired)
            (status, data) = try await attempt(try await signIn())
        }
        guard status == 200 else { throw APIError.httpError(statusCode: status, message: nil) }
        return try decoder.decode([NotificationItem].self, from: data)
    }

    func getUnreadNotificationCount() async throws -> UnreadCount {
        try await request("api/notifications/unread-count")
    }

    func markNotificationRead(id: Int) async throws {
        try await requestVoid("api/notifications/\(id)/read", method: "POST")
    }

    func markAllNotificationsRead() async throws {
        try await requestVoid("api/notifications/read-all", method: "POST")
    }

    // MARK: - Series Recap

    func getSeriesRecap(seriesName: String) async throws -> SeriesRecapResponse {
        let encoded = seriesName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? seriesName
        return try await request("api/series/\(encoded)/recap")
    }

    // MARK: - Audiobook Recap (Catch Up)

    func getAiStatus() async throws -> AiStatusResponse {
        try await request("api/settings/ai/status")
    }

    func getAudiobookRecap(audiobookId: Int) async throws -> AudiobookRecapResponse {
        try await request("api/audiobooks/\(audiobookId)/recap")
    }

    func clearAudiobookRecap(audiobookId: Int) async throws {
        try await requestVoid("api/audiobooks/\(audiobookId)/recap", method: "DELETE")
    }

    func getPreviousBookStatus(audiobookId: Int) async throws -> PreviousBookStatusResponse {
        try await request("api/audiobooks/\(audiobookId)/previous-book-status")
    }

    // MARK: - Session

    /// Make sure the stored access token is usable before handing it to
    /// something that cannot refresh it itself (AVPlayer's stream headers,
    /// background downloads). Any authenticated call does it: a 401 runs the
    /// single-flight refresh. Returns false when the session could not be
    /// confirmed (offline, logged out).
    @discardableResult
    func ensureFreshToken() async -> Bool {
        do {
            let _: User = try await request("api/profile")
            return true
        } catch {
            return false
        }
    }

    /// What the server would send for a stream right now, without the body:
    /// status, length and ETag. Used to tell whether a downloaded file still
    /// matches the server's file.
    func streamInfo(for audiobookId: Int) async throws -> (statusCode: Int, contentLength: Int64?, etag: String?) {
        guard let url = streamURL(for: audiobookId) else { throw APIError.notAuthenticated }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        for (field, value) in authHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let response: URLResponse
        do {
            (_, response) = try await session.data(for: request)
        } catch {
            throw APIError.networkError(error)
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        let length = (http.value(forHTTPHeaderField: "Content-Length")).flatMap { Int64($0) }
        return (http.statusCode, length, http.value(forHTTPHeaderField: "ETag"))
    }

    // MARK: - Health

    func getHealth() async throws -> HealthResponse {
        try await request("api/health")
    }

    // MARK: - Admin: Users

    func getUsers() async throws -> [AdminUser] {
        try await request("api/users")
    }

    func createUser(username: String, password: String, isAdmin: Bool) async throws -> AdminUser {
        let body = CreateUserRequest(username: username, password: password, isAdmin: isAdmin)
        return try await request("api/users", method: "POST", body: body)
    }

    func deleteUser(id: Int) async throws {
        try await requestVoid("api/users/\(id)", method: "DELETE")
    }

    // MARK: - Admin: Maintenance

    func scanLibrary() async throws -> ScanResponse {
        try await request("api/maintenance/scan-library", method: "POST")
    }

    func forceRescan() async throws -> ScanResponse {
        try await request("api/maintenance/force-rescan", method: "POST")
    }

    // MARK: - Admin Metadata

    func updateAudiobook(id: Int, update: AudiobookUpdateRequest) async throws -> Audiobook {
        // Server returns { message, audiobook, fileReorganized } — extract the audiobook
        // Use a wrapper since the response shape differs from a plain Audiobook
        struct UpdateResponse: Codable { let audiobook: Audiobook? }
        // Try decoding as wrapper first, fall back to direct Audiobook
        do {
            let response: UpdateResponse = try await request("api/audiobooks/\(id)", method: "PUT", body: update)
            if let book = response.audiobook { return book }
        } catch {}
        // PUT might also return just { message, fileReorganized } — re-fetch
        try await requestVoid("api/audiobooks/\(id)", method: "PUT", body: update)
        return try await getAudiobook(id: id)
    }

    func refreshMetadata(audiobookId: Int) async throws -> Audiobook {
        let response: RefreshMetadataResponse = try await request("api/audiobooks/\(audiobookId)/refresh-metadata", method: "POST")
        return response.audiobook
    }

    func searchMetadata(audiobookId: Int, title: String?, author: String?) async throws -> [MetadataSearchResult] {
        var queryItems: [URLQueryItem] = []
        if let title = title, !title.isEmpty { queryItems.append(URLQueryItem(name: "title", value: title)) }
        if let author = author, !author.isEmpty { queryItems.append(URLQueryItem(name: "author", value: author)) }
        let response: MetadataSearchResponse = try await request("api/audiobooks/\(audiobookId)/search-audnexus", queryItems: queryItems.isEmpty ? nil : queryItems)
        return response.results
    }

    func embedMetadata(audiobookId: Int) async throws -> EmbedMetadataResponse {
        try await request("api/audiobooks/\(audiobookId)/embed-metadata", method: "POST")
    }

    func fetchChapters(audiobookId: Int, asin: String) async throws -> FetchChaptersResponse {
        try await request("api/audiobooks/\(audiobookId)/fetch-chapters", method: "POST", body: FetchChaptersRequest(asin: asin))
    }

    func updateChapters(audiobookId: Int, chapters: [ChapterUpdate]) async throws {
        try await requestVoid("api/audiobooks/\(audiobookId)/chapters", method: "PUT", body: ChapterUpdateRequest(chapters: chapters))
    }

    func deleteAudiobook(id: Int) async throws {
        try await requestVoid("api/audiobooks/\(id)", method: "DELETE")
    }

    func convertToM4B(audiobookId: Int) async throws -> ConvertResponse {
        try await request("api/audiobooks/\(audiobookId)/convert-to-m4b", method: "POST")
    }

    func getConversionStatus(audiobookId: Int) async throws -> ConversionStatusResponse {
        try await request("api/audiobooks/\(audiobookId)/conversion-status")
    }

    // MARK: - Upload

    func uploadAudiobook(fileData: Data, fileName: String, mimeType: String, title: String?, author: String?, narrator: String?, onProgress: @escaping @MainActor (Double) -> Void) async throws -> UploadResponse {
        let boundary = UUID().uuidString

        var body = Data()

        // File part
        body.append("--\(boundary)\r\n".data(using: .utf8) ?? Data())
        body.append("Content-Disposition: form-data; name=\"audiobook\"; filename=\"\(fileName)\"\r\n".data(using: .utf8) ?? Data())
        body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8) ?? Data())
        body.append(fileData)
        body.append("\r\n".data(using: .utf8) ?? Data())

        // Optional metadata
        if let title, !title.isEmpty {
            body.append("--\(boundary)\r\n".data(using: .utf8) ?? Data())
            body.append("Content-Disposition: form-data; name=\"title\"\r\n\r\n".data(using: .utf8) ?? Data())
            body.append("\(title)\r\n".data(using: .utf8) ?? Data())
        }
        if let author, !author.isEmpty {
            body.append("--\(boundary)\r\n".data(using: .utf8) ?? Data())
            body.append("Content-Disposition: form-data; name=\"author\"\r\n\r\n".data(using: .utf8) ?? Data())
            body.append("\(author)\r\n".data(using: .utf8) ?? Data())
        }
        if let narrator, !narrator.isEmpty {
            body.append("--\(boundary)\r\n".data(using: .utf8) ?? Data())
            body.append("Content-Disposition: form-data; name=\"narrator\"\r\n\r\n".data(using: .utf8) ?? Data())
            body.append("\(narrator)\r\n".data(using: .utf8) ?? Data())
        }

        body.append("--\(boundary)--\r\n".data(using: .utf8) ?? Data())

        let data = try await authorizedUpload(
            endpoint: "api/upload",
            contentType: "multipart/form-data; boundary=\(boundary)",
            body: body,
            onProgress: onProgress
        )

        return try decoder.decode(UploadResponse.self, from: data)
    }

    // MARK: - URL Builders

    /// Headers for media requests the app builds itself (streams, covers,
    /// downloads): the bearer token plus the client identification headers.
    var authHeaders: [String: String] {
        var headers = ClientInfo.headers
        if let token = authRepository.token {
            headers["Authorization"] = "Bearer \(token)"
        }
        return headers
    }

    /// Scopes per-account local state (offline progress queue). Nil when
    /// signed out.
    var accountKey: String? {
        authRepository.accountKey
    }

    func coverURL(for audiobookId: Int) -> URL? {
        guard let baseURL = authRepository.serverURL else { return nil }
        return CoverURL.make(baseURL: baseURL, audiobookId: audiobookId)
    }

    /// A server-resized cover, at least `width` pixels wide (see `CoverURL`).
    func coverURL(for audiobookId: Int, width: Int) -> URL? {
        guard let baseURL = authRepository.serverURL else { return nil }
        return CoverURL.make(baseURL: baseURL, audiobookId: audiobookId, width: width)
    }

    func streamURL(for audiobookId: Int) -> URL? {
        guard let baseURL = authRepository.serverURL else { return nil }
        return baseURL.appendingPathComponent("api/audiobooks/\(audiobookId)/stream")
    }

    /// The URL for a remote stream mode (`/stream` or the HLS master).
    func streamURL(for audiobookId: Int, mode: StreamMode) -> URL? {
        guard let baseURL = authRepository.serverURL else { return nil }
        return StreamingPolicy.url(for: mode, baseURL: baseURL, audiobookId: audiobookId)
    }

    /// Ask for the HLS master playlist directly, to learn what AVPlayer can't
    /// tell us after an HLS item fails: 415 (not AAC/MP4), or a new
    /// `X-File-Version` (the file changed under the loaded playlist).
    func probeHLSMaster(for audiobookId: Int, timeout: TimeInterval = 15) async -> HLSProbeResult {
        guard let url = streamURL(for: audiobookId, mode: .hls(preferLow: false)) else { return .failed(statusCode: nil) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        for (field, value) in authHeaders {
            request.setValue(value, forHTTPHeaderField: field)
        }
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return .failed(statusCode: nil) }
        switch http.statusCode {
        case 200:
            return .available(fileVersion: http.value(forHTTPHeaderField: "X-File-Version"))
        case 415:
            return .unsupported
        default:
            return .failed(statusCode: http.statusCode)
        }
    }

    func avatarURL() -> URL? {
        guard let baseURL = authRepository.serverURL else { return nil }
        return baseURL.appendingPathComponent("api/profile/avatar")
    }
}

// MARK: - Request/Response Types

private struct ErrorResponse: Codable {
    let message: String?
    let error: String?
    /// Machine-readable code, e.g. `REMOTE_UNAVAILABLE` (linked servers).
    let code: String?

    enum CodingKeys: String, CodingKey { case message, error, code }

    // Each field on its own, so an unexpected type in one (a numeric `code`)
    // doesn't lose the human-readable message.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = (try? container.decodeIfPresent(String.self, forKey: .message)) ?? nil
        error = (try? container.decodeIfPresent(String.self, forKey: .error)) ?? nil
        code = (try? container.decodeIfPresent(String.self, forKey: .code)) ?? nil
    }

    /// The Sappho server inconsistently uses either `error` or `message`
    /// for the human-readable text depending on the endpoint. This getter
    /// returns whichever one is populated so callers don't have to guess.
    var displayMessage: String? {
        error ?? message
    }
}

private struct LoginRequest: Codable {
    let username: String
    let password: String
}

private struct ProgressUpdateRequest: Codable {
    let position: Int
    let completed: Int
    let state: String
    /// Omitted (nil) for live updates; `true` for offline-queue replays.
    let isReplay: Bool?
}

private struct ProfileUpdateRequest: Codable {
    let displayName: String?
    let email: String?
}

private struct PasswordUpdateRequest: Codable {
    let currentPassword: String
    let newPassword: String
}

private struct RatingRequest: Codable {
    let rating: Int?
    let review: String?
}

private struct CreateCollectionRequest: Codable {
    let name: String
    let description: String?
    let isPublic: Bool

    enum CodingKeys: String, CodingKey {
        case name, description
        case isPublic = "is_public"
    }
}

/// A nil value is left out of the JSON.
private struct WishlistSettingsRequest: Codable {
    let name: String?
    let isPublic: Bool?

    enum CodingKeys: String, CodingKey {
        case name
        case isPublic = "is_public"
    }
}

private struct WishlistItemRequest: Codable {
    let text: String
}

private struct WishlistOrderRequest: Codable {
    let order: [Int]
}

private struct AddToCollectionRequest: Codable {
    let audiobookId: Int

    enum CodingKeys: String, CodingKey {
        case audiobookId = "audiobook_id"
    }
}

private struct CreateUserRequest: Codable {
    let username: String
    let password: String
    let isAdmin: Bool

    enum CodingKeys: String, CodingKey {
        case username, password
        case isAdmin = "is_admin"
    }
}
