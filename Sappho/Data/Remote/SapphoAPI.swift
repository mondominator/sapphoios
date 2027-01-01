import Foundation
import UIKit

enum APIError: Error, LocalizedError {
    case invalidURL
    case notAuthenticated
    case invalidResponse
    /// `code` is the server's machine-readable error code (`"code"` in the
    /// body, e.g. `REMOTE_UNAVAILABLE`), when it sends one.
    case httpError(statusCode: Int, message: String?, code: String? = nil)
    case decodingError(Error)
    case networkError(Error)

    var isUnauthorized: Bool {
        if case .httpError(statusCode: 401, _, _) = self { return true }
        return false
    }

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

    /// Until no refresh of this token is under way.
    func finish(_ refreshToken: String) async {
        _ = try? await inFlight[refreshToken]?.value
    }
}

/// Time from iOS to finish something small after the app left the screen.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    static func begin() -> @MainActor () -> Void {
        let time = BackgroundTime()
        time.id = UIApplication.shared.beginBackgroundTask(withName: "Renew the sign-in") { time.end() }
        return { time.end() }
    }

    private func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Signed out here, while the server may not know yet.
struct EndedSession: Codable {
    /// How long the server takes a refresh token.
    static let life: TimeInterval = 90 * 24 * 3600

    var id = UUID()
    let serverURL: URL
    var token: String
    var refreshToken: String?
    var endedAt = Date()
}

/// In the Keychain, like the tokens of the sign-in itself.
struct EndedSessionStore {
    static let key = "endedSessions"
    private let keychain = KeychainService()

    func all() -> [EndedSession] {
        keychain.getData(Self.key).flatMap { try? JSONDecoder().decode([EndedSession].self, from: $0) } ?? []
    }

    /// Adds it, or replaces the one with the same id.
    func save(_ session: EndedSession) {
        write(all().filter { $0.id != session.id } + [session])
    }

    func remove(_ id: UUID) {
        write(all().filter { $0.id != id })
    }

    private func write(_ sessions: [EndedSession]) {
        if sessions.isEmpty {
            keychain.delete(Self.key)
        } else if let data = try? JSONEncoder().encode(sessions) {
            keychain.setData(data, forKey: Self.key)
        }
    }
}

@Observable
class SapphoAPI {
    private let authRepository: AuthRepository
    private let session: URLSession
    private let decoder: JSONDecoder
    private let refreshCoordinator = TokenRefreshCoordinator()
    /// What a refresh brought for a sign-in that had ended by then, and the
    /// refresh token it used. For `signOut`, which ends that session.
    @ObservationIgnored @MainActor private var renewedTooLate: (used: String, tokens: RefreshResponse)?

    private let endedSessions = EndedSessionStore()
    @ObservationIgnored @MainActor private var sessionsBeingEnded: Set<UUID> = []

    /// Asks iOS not to suspend the app until the returned closure is called.
    typealias KeepAwake = @MainActor () -> (@MainActor () -> Void)
    private let keepAwake: KeepAwake

    init(authRepository: AuthRepository, session: URLSession = .shared, keepAwake: @escaping KeepAwake = BackgroundTime.begin) {
        self.keepAwake = keepAwake
        self.authRepository = authRepository
        self.session = session
        self.decoder = JSONDecoder()

        // Saved covers are for the person who loaded them. An expired sign-in
        // is still the same person's.
        var account = authRepository.accountKey
        _ = authRepository.addSignInListener { [weak authRepository] in
            guard let authRepository, authRepository.accountKey != account else { return }
            account = authRepository.accountKey
            ImageCache.shared.removeAll()
            URLCache.shared.removeAllCachedResponses()
        }
    }

    // MARK: - Work of several requests

    /// The sign-in that the requests of the current task belong to.
    @TaskLocal private static var job: AuthRepository.Session?

    /// Runs work that takes several requests for the person signed in now. Its
    /// requests are sent as that person or not at all (`notAuthenticated`), and
    /// it is cancelled as soon as somebody else signs in, or nobody is signed in
    /// any more. `account` is given where the work was asked for a moment ago.
    @MainActor
    func asOneJob<T>(account: String? = nil, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        guard let started = Self.job ?? authRepository.session, isCurrent(started),
              account == nil || account == started.accountKey else { throw APIError.notAuthenticated }
        let task = Self.$job.withValue(started) { Task { try await work() } }
        let listener = authRepository.addSignInListener { [weak self] in
            MainActor.assumeIsolated {
                if self?.isCurrent(started) != true { task.cancel() }
            }
        }
        defer { authRepository.removeSignInListener(listener) }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    @MainActor
    private func isCurrent(_ signIn: AuthRepository.Session) -> Bool {
        authRepository.session?.isSameSignIn(as: signIn) == true
    }

    /// Called on the main thread when somebody signed in or out.
    func onSignInChange(_ action: @escaping () -> Void) {
        _ = authRepository.addSignInListener(action)
    }

    var isSignedIn: Bool { authRepository.isAuthenticated }

    // MARK: - Token Refresh

    private func refresh(_ signIn: AuthRepository.Session) async throws {
        guard let refreshToken = signIn.refreshToken else { throw APIError.notAuthenticated }
        try await refreshCoordinator.refresh(refreshToken) { [weak self] in
            guard let self else { throw APIError.notAuthenticated }
            // The server takes a refresh token once. In the background iOS could
            // suspend the app between its answer and saving the new one.
            let done = await self.keepAwake()
            do {
                try await self.performRefresh(at: signIn.serverURL, refreshToken: refreshToken)
            } catch {
                await done()
                throw error
            }
            await done()
        }
    }

    /// POST /api/auth/refresh. Rotates both tokens on success, for the sign-in
    /// it was made for only. Throws a 401 only when the server itself refused
    /// the refresh token (see AuthFailurePolicy); without a connection, or with
    /// any other answer, the sign-in may still be good. Deliberately does NOT go through `request()`, so a
    /// 401 here can never recurse back into the refresh path.
    private func performRefresh(at baseURL: URL, refreshToken: String) async throws {
        // Renewed by another request in the meantime: a used refresh token must
        // not be sent again. Or signed out: the callers look at the session.
        guard await MainActor.run(body: { authRepository.refreshToken == refreshToken }) else { return }

        let refreshed = try await renewedTokens(at: baseURL, refreshToken: refreshToken)
        try await MainActor.run {
            // Signed out while the server was answering: the new tokens are
            // for a session that is over, or for somebody else's.
            guard authRepository.refreshToken == refreshToken, authRepository.serverURL == baseURL else {
                renewedTooLate = (refreshToken, refreshed)
                throw APIError.notAuthenticated
            }
            authRepository.updateTokens(token: refreshed.token, refreshToken: refreshed.refreshToken)
        }
    }

    private func renewedTokens(at baseURL: URL, refreshToken: String) async throws -> RefreshResponse {
        guard let url = URLComponents(url: baseURL.appendingPathComponent("api/auth/refresh"), resolvingAgainstBaseURL: true)?.url else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url, timeoutInterval: 20)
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

        // Sent on to another address, the answer is somebody else's.
        if httpResponse.url?.host() == url.host(), httpResponse.url?.path() == url.path(),
           AuthFailurePolicy.isRefreshRefused(statusCode: httpResponse.statusCode, body: data) {
            throw APIError.httpError(statusCode: 401, message: "Session expired. Please log in again.")
        }

        guard 200..<300 ~= httpResponse.statusCode,
              let refreshed = try? decoder.decode(RefreshResponse.self, from: data),
              !refreshed.token.isEmpty, !refreshed.refreshToken.isEmpty else {
            throw APIError.invalidResponse
        }
        return refreshed
    }

    private struct LogoutAnswer: Decodable {
        let message: String
    }

    private struct RefreshRequest: Encodable {
        let refreshToken: String
    }

    // MARK: - Base Request Methods

    private func request<T: Decodable>(
        _ endpoint: String,
        method: String = "GET",
        body: Encodable? = nil,
        queryItems: [URLQueryItem]? = nil
    ) async throws -> T {
        let data = try await authorized(
            endpoint, method: method, body: try body.map { try JSONEncoder().encode($0) }, queryItems: queryItems
        )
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

    private func requestVoid(_ endpoint: String, method: String = "GET", body: Encodable? = nil) async throws {
        _ = try await authorized(endpoint, method: method, body: try body.map { try JSONEncoder().encode($0) })
    }

    /// Every authenticated request. It stays with the sign-in it started with:
    /// address and token are taken together, and when somebody else is signed
    /// in by the time the server refuses the token, it ends there with
    /// `notAuthenticated` and leaves the new sign-in alone.
    ///
    /// A 401 on an expired access token: refresh once, then replay. Only 401
    /// (not 403) is refreshable.
    private func authorized(
        _ endpoint: String,
        method: String,
        contentType: String = "application/json",
        body: Data? = nil,
        queryItems: [URLQueryItem]? = nil,
        send: ((URLRequest) async throws -> (Data, URLResponse))? = nil
    ) async throws -> Data {
        guard let started = await authRepository.session else { throw APIError.notAuthenticated }
        if let job = Self.job, !started.isSameSignIn(as: job) { throw APIError.notAuthenticated }

        // appendingPathComponent preserves any subpath in the server URL (e.g.
        // https://host/sappho), whereas URL(string:relativeTo:) resolves
        // relative to the host root and drops it (RFC 3986).
        var components = URLComponents(
            url: started.serverURL.appendingPathComponent(endpoint), resolvingAgainstBaseURL: true
        )
        components?.queryItems = queryItems?.filter { $0.value != nil }
        guard let url = components?.url else { throw APIError.invalidURL }

        func attempt(_ signIn: AuthRepository.Session) async throws -> (response: HTTPURLResponse, data: Data) {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            ClientInfo.apply(to: &request)
            request.setValue("Bearer \(signIn.token)", forHTTPHeaderField: "Authorization")

            let data: Data
            let response: URLResponse
            do {
                if let send {
                    (data, response) = try await send(request)
                } else {
                    request.httpBody = body
                    (data, response) = try await session.data(for: request)
                }
            } catch {
                throw APIError.networkError(error)
            }
            guard let response = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            return (response, data)
        }

        /// The same sign-in as it is now: its tokens may have been renewed.
        func current() async throws -> AuthRepository.Session {
            guard let now = await authRepository.session, now.isSameSignIn(as: started) else {
                throw APIError.notAuthenticated
            }
            return now
        }

        var used = started
        var (response, data) = try await attempt(used)
        var retried = false
        if response.statusCode == 401 {
            let expired = try await current()
            // Another request may have renewed the token in the meantime.
            let isRenewed = expired.token != used.token
            if isRenewed || expired.refreshToken != nil {
                do {
                    if !isRenewed { try await refresh(expired) }
                } catch let refusal as APIError where refusal.isUnauthorized {
                    try await endSession(expired)
                    throw refusal
                }
                used = try await current()
                (response, data) = try await attempt(used)
                retried = true
            }
        }
        try await checkStatus(response, data: data, signIn: used, retriedWithFreshToken: retried)
        return data
    }

    /// Signs out when `signIn` is still the one in use, and throws
    /// `notAuthenticated` when it is not.
    @MainActor
    private func endSession(_ signIn: AuthRepository.Session) throws {
        guard let now = authRepository.session, now.isSameSignIn(as: signIn) else { throw APIError.notAuthenticated }
        // Renewed by another request in the meantime: it goes on.
        guard now.token == signIn.token else { return }
        authRepository.clearToken()
    }

    /// Non-2xx handling shared by every authenticated request.
    ///
    /// Only a 401 that a fresh token could not have caused ends the session,
    /// and only when it is the server's: a proxy or a network's sign-in page
    /// can answer in its place.
    /// A 403 never does: the server sends it for a VALID token that a policy
    /// forbids (admin-only routes, SSO password changes, must_change_password),
    /// and clearing the token on it trapped must-change-password users in a
    /// login loop. A must_change_password 403 instead raises the flag that
    /// shows the change-password screen.
    private func checkStatus(_ httpResponse: HTTPURLResponse, data: Data, signIn: AuthRepository.Session, retriedWithFreshToken: Bool) async throws {
        let status = httpResponse.statusCode
        guard !(200..<300 ~= status) else { return }

        if AuthFailurePolicy.shouldClearSession(statusCode: status, retriedWithFreshToken: retriedWithFreshToken),
           AuthFailurePolicy.isFromServer(data) {
            try await endSession(signIn)
            throw APIError.httpError(statusCode: status, message: "Session expired. Please log in again.")
        }

        if AuthFailurePolicy.isPasswordChangeRequired(statusCode: status, body: data) {
            await MainActor.run {
                guard authRepository.session?.isSameSignIn(as: signIn) == true else { return }
                authRepository.setMustChangePassword(true)
            }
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

    /// Shared primitive for authorized multipart uploads: `authorized` with
    /// real byte-level progress via a task-specific delegate when `onProgress`
    /// is provided.
    private func authorizedUpload(
        endpoint: String,
        contentType: String,
        body: Data,
        onProgress: (@MainActor (Double) -> Void)? = nil
    ) async throws -> Data {
        let delegate = onProgress.map { UploadProgressDelegate(onProgress: $0) }
        return try await authorized(endpoint, method: "POST", contentType: contentType) { [session] request in
            try await session.upload(for: request, from: body, delegate: delegate)
        }
    }

    // MARK: - Authentication

    /// Throws `LoginCodeRequired` for an account with two-step sign-in.
    func login(serverURL: URL, username: String, password: String) async throws -> AuthResponse {
        let data = try await postSignIn(
            serverURL, "api/auth/login", body: LoginRequest(username: username, password: password)
        )
        if let answer = try? decoder.decode(LoginCodeAnswer.self, from: data), answer.mfaRequired {
            throw LoginCodeRequired(mfaToken: answer.mfaToken)
        }
        return try decoder.decode(AuthResponse.self, from: data)
    }

    /// The second step: a code from the authenticator app, or a backup code.
    func verifyLoginCode(serverURL: URL, mfaToken: String, code: String) async throws -> AuthResponse {
        // Typed as "123 456"; the server wants the digits only.
        let body = VerifyLoginCodeRequest(mfaToken: mfaToken, code: code.filter { $0.isLetter || $0.isNumber })
        let data = try await postSignIn(serverURL, "api/auth/verify-mfa", body: body)
        return try decoder.decode(AuthResponse.self, from: data)
    }

    private func postSignIn(_ serverURL: URL, _ endpoint: String, body: Encodable) async throws -> Data {
        var request = URLRequest(url: serverURL.appendingPathComponent(endpoint))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        ClientInfo.apply(to: &request)
        request.httpBody = try JSONEncoder().encode(body)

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
        return data
    }

    /// Signs out on this device at once, then tells the server, which ends the
    /// session there too. Without an answer it is told later.
    @MainActor
    func signOut() {
        let session = authRepository.session
        authRepository.clear()
        guard let session else { return }
        let ended = EndedSession(serverURL: session.serverURL, token: session.token, refreshToken: session.refreshToken)
        endedSessions.save(ended)
        end([ended])
    }

    /// At launch, and when the network returns.
    @MainActor
    func endSignedOutSessions() {
        end(endedSessions.all())
    }

    @MainActor
    private func end(_ sessions: [EndedSession]) {
        let new = sessions.filter { !sessionsBeingEnded.contains($0.id) }
        guard !new.isEmpty else { return }
        sessionsBeingEnded.formUnion(new.map(\.id))
        let done = keepAwake()
        Task {
            for session in new {
                if await endOnServer(session) { endedSessions.remove(session.id) }
                sessionsBeingEnded.remove(session.id)
            }
            done()
        }
    }

    /// The server takes only a valid access token here, so an expired one is
    /// renewed once. The new tokens are for this alone. False when the server
    /// has to be told again.
    @MainActor
    private func endOnServer(_ session: EndedSession) async -> Bool {
        guard session.endedAt.timeIntervalSinceNow > -EndedSession.life else { return true }
        var ended = session
        if let refreshToken = ended.refreshToken {
            await refreshCoordinator.finish(refreshToken)
            if let late = renewedTooLate, late.used == refreshToken {
                renewedTooLate = nil
                ended.token = late.tokens.token
                ended.refreshToken = late.tokens.refreshToken
                endedSessions.save(ended)
            }
        }
        var status = await sendLogout(at: ended.serverURL, token: ended.token, refreshToken: ended.refreshToken)
        if status == 401, let refreshToken = ended.refreshToken {
            do {
                let renewed = try await renewedTokens(at: ended.serverURL, refreshToken: refreshToken)
                ended.token = renewed.token
                ended.refreshToken = renewed.refreshToken
                endedSessions.save(ended)
                status = await sendLogout(at: ended.serverURL, token: ended.token, refreshToken: ended.refreshToken)
            } catch let refusal as APIError where refusal.isUnauthorized {
                return true // It is over there.
            } catch {
                return false
            }
        }
        guard let status else { return false }
        return 200..<300 ~= status || [401, 403, 404].contains(status)
    }

    /// The status of the server's answer. Nil without one, also when a
    /// network's sign-in page or a proxy answers in its place.
    private func sendLogout(at serverURL: URL, token: String, refreshToken: String?) async -> Int? {
        var request = URLRequest(url: serverURL.appendingPathComponent("api/auth/logout"), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        ClientInfo.apply(to: &request)
        request.httpBody = try? JSONEncoder().encode(["refreshToken": refreshToken])
        guard let (data, response) = try? await session.data(for: request), let answer = response as? HTTPURLResponse,
              answer.url?.host() == request.url?.host(), answer.url?.path() == request.url?.path() else { return nil }
        let isFromServer = 200..<300 ~= answer.statusCode
            ? (try? decoder.decode(LogoutAnswer.self, from: data)) != nil
            : AuthFailurePolicy.isFromServer(data)
        return isFromServer ? answer.statusCode : nil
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
        try await asOneJob { try await self.loadAllAudiobookPages(filter: filter) }
    }

    private func loadAllAudiobookPages(filter: [URLQueryItem]) async throws -> [Audiobook] {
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
        try await getAllAudiobookPages(filter: [URLQueryItem(name: "series", value: series), Self.exactName])
    }

    func getAudiobooksByAuthor(_ author: String) async throws -> [Audiobook] {
        // Without a limit the server returns only its default 50.
        try await getAllAudiobookPages(filter: [URLQueryItem(name: "author", value: author), Self.exactName])
    }

    /// Only this author or series, and not every name that contains it. Older
    /// servers ignore it.
    private static let exactName = URLQueryItem(name: "exact", value: "true")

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

    /// Answers with the place the book was at when it was marked finished.
    func markNotFinished(audiobookId: Int) async throws -> Progress {
        try await request("api/audiobooks/\(audiobookId)/finished", method: "DELETE")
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

    /// `allowAdds`: whether others may add books to it while it is public.
    func createCollection(name: String, description: String? = nil, isPublic: Bool = false, allowAdds: Bool? = nil) async throws -> Collection {
        let body = CollectionRequest(name: name, description: description, isPublic: isPublic, allowAdds: allowAdds)
        return try await request("api/collections", method: "POST", body: body)
    }

    func updateCollection(id: Int, name: String, description: String?, isPublic: Bool, allowAdds: Bool?) async throws {
        let body = CollectionRequest(name: name, description: description, isPublic: isPublic, allowAdds: allowAdds)
        try await requestVoid("api/collections/\(id)", method: "PUT", body: body)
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

    /// Takes the review with it.
    func deleteRating(audiobookId: Int) async throws {
        try await requestVoid("api/ratings/audiobook/\(audiobookId)", method: "DELETE")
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

        let used = try await signIn()
        var (status, data) = try await attempt(used)
        let expired = try await signIn()
        let isRenewed = expired.token != used.token
        if status == 401, isRenewed || expired.refreshToken != nil {
            // Throws the server's refusal, or that it could not be reached.
            if !isRenewed { try await refresh(expired) }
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

    /// The request for a download, with a token that is good for a while: the
    /// system sends it, and cannot renew it.
    func downloadRequest(for audiobookId: Int) async throws -> URLRequest {
        guard let started = await authRepository.session else { throw APIError.notAuthenticated }
        await ensureFreshToken()
        guard let now = await authRepository.session, now.isSameSignIn(as: started) else {
            throw APIError.notAuthenticated
        }
        var request = URLRequest(url: now.serverURL.appendingPathComponent("api/audiobooks/\(audiobookId)/stream"))
        ClientInfo.apply(to: &request)
        request.setValue("Bearer \(now.token)", forHTTPHeaderField: "Authorization")
        return request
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
        return try await asOneJob {
            // Try decoding as wrapper first, fall back to direct Audiobook
            do {
                let response: UpdateResponse = try await self.request("api/audiobooks/\(id)", method: "PUT", body: update)
                if let book = response.audiobook { return book }
            } catch {}
            // PUT might also return just { message, fileReorganized } — re-fetch
            try await self.requestVoid("api/audiobooks/\(id)", method: "PUT", body: update)
            return try await self.getAudiobook(id: id)
        }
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

private struct VerifyLoginCodeRequest: Encodable {
    let mfaToken: String
    let code: String

    enum CodingKeys: String, CodingKey {
        case mfaToken = "mfa_token"
        case code = "token"
    }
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

/// A nil value is left out of the JSON.
private struct CollectionRequest: Codable {
    let name: String
    let description: String?
    let isPublic: Bool
    let allowAdds: Bool?

    enum CodingKeys: String, CodingKey {
        case name, description
        case isPublic = "is_public"
        case allowAdds = "allow_adds"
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
