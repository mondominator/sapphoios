import Foundation
import AVFoundation
import CryptoKit

enum DownloadState: Equatable {
    case notDownloaded
    case downloading(progress: Double)
    case downloaded(localURL: URL)
    case failed(message: String)

    static func == (lhs: DownloadState, rhs: DownloadState) -> Bool {
        switch (lhs, rhs) {
        case (.notDownloaded, .notDownloaded):
            return true
        case (.downloading(let p1), .downloading(let p2)):
            return p1 == p2
        case (.downloaded(let u1), .downloaded(let u2)):
            return u1 == u2
        case (.failed(let m1), .failed(let m2)):
            return m1 == m2
        default:
            return false
        }
    }
}

/// Lightweight metadata cached locally so downloaded books can be displayed offline.
struct DownloadedBookMeta: Codable {
    let id: Int
    let title: String
    let author: String?
    let narrator: String?
    let series: String?
    let seriesPosition: Float?
    let duration: Int?
    let genre: String?
    let coverImage: String?
    var lastPosition: Int?
    var completed: Int?
    var chapters: [CachedChapter]?
    /// The server's `file_size` when this download was made. Compared with the
    /// current value to detect a replaced or merged file (nil for downloads
    /// made before it was recorded).
    var serverFileSize: Int64?
    /// The stream's ETag ("size-mtime") and the byte count actually saved.
    var etag: String?
    var downloadedBytes: Int64?
    /// The linked server a remote book comes from (nil for local books and
    /// for downloads made before it was recorded), so the source tag still
    /// shows offline.
    var source: BookSource?

    init(from audiobook: Audiobook) {
        self.id = audiobook.id
        self.title = audiobook.title
        self.author = audiobook.author
        self.narrator = audiobook.narrator
        self.series = audiobook.series
        self.seriesPosition = audiobook.seriesPosition
        self.duration = audiobook.duration
        self.genre = audiobook.genre
        self.coverImage = audiobook.coverImage
        self.lastPosition = audiobook.progress?.position
        self.completed = audiobook.progress?.completed
        self.chapters = audiobook.chapters?.map { CachedChapter(from: $0) }
        self.serverFileSize = audiobook.fileSize
        self.source = audiobook.source
    }

    func toAudiobook() -> Audiobook {
        // A finished book is back at 0.
        let progress: Progress? = if let pos = lastPosition, pos > 0 || completed == 1 {
            Progress(position: pos, completed: completed ?? 0)
        } else {
            nil
        }
        return Audiobook(
            id: id,
            title: title,
            author: author,
            narrator: narrator,
            series: series,
            seriesPosition: seriesPosition,
            duration: duration,
            genre: genre,
            coverImage: coverImage,
            fileCount: 1,
            createdAt: "",
            progress: progress,
            chapters: chapters?.map { $0.toChapter() },
            source: source
        )
    }
}

/// Minimal chapter data for offline cache.
struct CachedChapter: Codable {
    let id: Int
    let audiobookId: Int
    let chapterNumber: Int
    let startTime: Double
    let duration: Double?
    let title: String?

    init(from chapter: Chapter) {
        self.id = chapter.id
        self.audiobookId = chapter.audiobookId
        self.chapterNumber = chapter.chapterNumber
        self.startTime = chapter.startTime
        self.duration = chapter.duration
        self.title = chapter.title
    }

    func toChapter() -> Chapter {
        Chapter(id: id, audiobookId: audiobookId, chapterNumber: chapterNumber, startTime: startTime, duration: duration, title: title)
    }
}

// MARK: - DownloadManager

/// Manages audiobook downloads with background URL session support.
///
/// This class uses the singleton pattern (`DownloadManager.shared`) because:
/// 1. It must handle background URL session delegate callbacks from the system
/// 2. `AppDelegate` must forward background session events to the same instance
/// 3. `URLSession` background sessions require a single delegate for the app lifetime
@Observable
class DownloadManager: NSObject {
    static let shared = DownloadManager()

    static let sessionIdentifier = "com.sappho.audiobooks.download"

    var downloads: [Int: DownloadState] = [:]
    var backgroundCompletionHandler: (() -> Void)?

    /// Cached metadata for downloaded books — available offline.
    private(set) var cachedMeta: [Int: DownloadedBookMeta] = [:]

    private var downloadTasks: [Int: URLSessionDownloadTask] = [:]
    /// Metadata for downloads in flight, persisted at enqueue time so a
    /// transfer that completes after the app was killed (the background
    /// session relaunches us) still gets its title, chapters and server size.
    /// It used to live in memory only, so such books were saved without
    /// metadata and never appeared in the offline list.
    private var pendingMeta: [Int: DownloadedBookMeta] = [:]
    /// Resume data captured when a download is cancelled or breaks off, keyed by
    /// audiobook id. Consumed by the next download(audiobook:) call for the same
    /// book so the transfer picks up where it left off instead of restarting.
    private(set) var resumeDataByBook: [Int: Data] = [:]
    /// Tasks that began with resume data. The server may not take it any more
    /// (an old sign-in, another file): then the download starts from the beginning.
    private var resumedTasks: Set<Int> = []
    private var api: SapphoAPI?
    /// Whose downloads these are. The files of everybody else stay where they
    /// are, unseen, until that person signs in again.
    private var account: String?
    /// The folder name of the account that files and tasks without one belong
    /// to, once there is one.
    private var ownerOfOldDownloads: String?
    private var ownsOldDownloads: Bool {
        ownerOfOldDownloads == nil || ownerOfOldDownloads == Self.folderName(of: account)
    }
    private var _session: URLSession?
    @ObservationIgnored private let sessionConfiguration: () -> URLSessionConfiguration

    private var session: URLSession {
        if let existing = _session {
            return existing
        }
        // On the main thread, where the account changes.
        let newSession = URLSession(configuration: sessionConfiguration(), delegate: self, delegateQueue: .main)
        _session = newSession
        return newSession
    }

    /// Holds a folder for each account, and the files of versions that kept no
    /// account with a download. Created (and excluded from backup) once.
    @ObservationIgnored private let root: URL
    /// The folder of `account`; `root` when nobody is signed in. Stored because
    /// this is on hot paths: localURL(for:) runs twice per play().
    @ObservationIgnored private var downloadsDirectory: URL

    private static func makeRoot() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        var downloads = appSupport.appendingPathComponent("Downloads", isDirectory: true)

        if !FileManager.default.fileExists(atPath: downloads.path) {
            try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        }

        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? downloads.setResourceValues(values)

        return downloads
    }

    private static func backgroundConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.background(withIdentifier: sessionIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        return config
    }

    private var metadataURL: URL {
        downloadsDirectory.appendingPathComponent("metadata.json")
    }

    private var pendingMetadataURL: URL {
        downloadsDirectory.appendingPathComponent("pending.json")
    }

    /// The parameters are for tests.
    init(root: URL? = nil, configuration: (() -> URLSessionConfiguration)? = nil) {
        let root = root ?? Self.makeRoot()
        self.root = root
        downloadsDirectory = root
        sessionConfiguration = configuration ?? Self.backgroundConfiguration
        super.init()
        ownerOfOldDownloads = try? String(contentsOf: ownerURL, encoding: .utf8)
        loadMetadata()
        loadDownloadedFiles()
    }

    func configure(api: SapphoAPI) {
        self.api = api
        showDownloads(of: api.accountKey)
        api.onSignInChange { [weak self, weak api] in
            guard let self, api?.accountKey != self.account else { return }
            self.showDownloads(of: api?.accountKey)
        }
        reattachSession()
    }

    /// Show the downloads of this account and no others. What is still being
    /// downloaded for the account before ends: it was asked for with its sign-in.
    private func showDownloads(of account: String?) {
        downloadTasks.values.forEach { $0.cancel() }
        downloadTasks.removeAll()
        resumeDataByBook.removeAll()
        downloads.removeAll()
        // Their sign-in goes with them: what broke off starts over when they are back.
        if account != self.account { brokenOffBooks.forEach { keepBrokenOff($0, nil) } }

        self.account = account
        downloadsDirectory = root
        let folder = Self.folderName(of: account)
        if account != nil, ownerOfOldDownloads == nil { ownerOfOldDownloads = folder }
        // Also when there was no space for it before.
        if let owner = ownerOfOldDownloads, !FileManager.default.fileExists(atPath: ownerURL.path) {
            try? Data(owner.utf8).write(to: ownerURL, options: .atomic)
        }
        if account != nil {
            downloadsDirectory = root.appendingPathComponent(folder, isDirectory: true)
            try? FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        }
        loadMetadata()
        if account != nil, ownsOldDownloads { adoptOldDownloads() }
        loadDownloadedFiles()
    }

    /// The key contains the server's address, which makes no file name. Empty
    /// for nobody.
    private static func folderName(of account: String?) -> String {
        guard let account else { return "" }
        return SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private var ownerURL: URL { root.appendingPathComponent("owner") }

    /// Versions before this one kept no account with a download. Those belong
    /// to the first account this version knows, signed in or expired.
    private func adoptOldDownloads() {
        let fileManager = FileManager.default
        let books = Self.books(in: root)
        let metadata = root.appendingPathComponent(metadataURL.lastPathComponent)
        let pending = root.appendingPathComponent(pendingMetadataURL.lastPathComponent)
        guard !books.isEmpty || fileManager.fileExists(atPath: metadata.path)
                || fileManager.fileExists(atPath: pending.path) else { return }

        // The lists first: if the app is killed halfway, the next start goes on.
        cachedMeta.merge(Self.readMetadata(at: metadata)) { own, _ in own }
        pendingMeta.merge(Self.readMetadata(at: pending)) { own, _ in own }
        saveMetadata()
        savePendingMetadata()
        guard fileManager.fileExists(atPath: downloadsDirectory.path),
              Self.readMetadata(at: metadataURL).count == cachedMeta.count else {
            // No space. They stay in the old folder until the next start.
            downloadsDirectory = root
            loadMetadata()
            return
        }
        for (id, file) in books {
            if localURL(for: id) != nil {
                try? fileManager.removeItem(at: file)
            } else {
                try? fileManager.moveItem(at: file, to: downloadsDirectory.appendingPathComponent(file.lastPathComponent))
            }
        }
        try? fileManager.removeItem(at: metadata)
        try? fileManager.removeItem(at: pending)
    }

    /// The book of a task, or nil when it was started for somebody who is not
    /// signed in any more.
    private func bookId(of task: URLSessionTask) -> Int? {
        let parts = (task.taskDescription ?? "").split(separator: "|", maxSplits: 1)
        guard let id = parts.first.flatMap({ Int($0) }),
              parts.count == 1 ? ownsOldDownloads : String(parts[1]) == account else { return nil }
        return id
    }

    /// Recreate the background session at launch (and when iOS relaunches us
    /// for background-session events) so transfers that finished or progressed
    /// while the app was not running are delivered to a delegate. The session
    /// used to be created lazily by the first download() call, so completions
    /// that arrived after a relaunch were dropped and the completion handler
    /// iOS passed to the app delegate was never called.
    func reattachSession() {
        session.getAllTasks { [weak self] tasks in
            DispatchQueue.main.async {
                guard let self else { return }
                for case let task as URLSessionDownloadTask in tasks {
                    guard let id = self.bookId(of: task) else {
                        task.cancel()
                        continue
                    }
                    guard task.state == .running || task.state == .suspended else { continue }
                    self.downloadTasks[id] = task
                    if case .downloaded = self.downloads[id] { continue }
                    let expected = task.countOfBytesExpectedToReceive
                    let progress = expected > 0 ? Double(task.countOfBytesReceived) / Double(expected) : 0
                    self.downloads[id] = .downloading(progress: progress)
                }
            }
        }
    }

    // MARK: - Public Methods

    func download(audiobook: Audiobook) {
        guard let api, api.streamURL(for: audiobook.id) != nil else {
            downloads[audiobook.id] = .failed(message: "Could not create download URL")
            return
        }

        // Persist metadata now, not on completion: see pendingMeta.
        pendingMeta[audiobook.id] = DownloadedBookMeta(from: audiobook)
        savePendingMetadata()
        begin(audiobook.id, api: api)
    }

    /// Start, or go on with, a download whose metadata is in `pendingMeta`.
    private func begin(_ audiobookId: Int, api: SapphoAPI) {
        downloads[audiobookId] = .downloading(progress: 0)
        let account = self.account
        Task { @MainActor in
            let request = try? await api.downloadRequest(for: audiobookId)
            guard self.account == account else { return }
            if let request {
                self.startTask(for: audiobookId, request: request)
            } else {
                self.removePendingMeta(audiobookId)
                self.downloads[audiobookId] = .notDownloaded
            }
        }
    }

    // MARK: - Broken off

    /// Is there while a download that broke off waits to go on, also after the
    /// app was closed. It holds the resume data, or nothing if there was none.
    private func brokenOffURL(_ audiobookId: Int) -> URL {
        downloadsDirectory.appendingPathComponent(Self.brokenOffPrefix + String(audiobookId))
    }

    private static let brokenOffPrefix = "brokenoff-"

    /// The connection, unlike a full disk: that is no better at the next start.
    private static let connectionErrors: Set<Int> = [
        NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed,
        NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet, NSURLErrorResourceUnavailable,
        NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive, NSURLErrorDataNotAllowed,
        NSURLErrorSecureConnectionFailed, NSURLErrorBackgroundSessionWasDisconnected
    ]

    private static let brokenOffKeyName = "brokenOffDownloads"

    private static func sealed(_ data: Data) -> Data? {
        let keychain = KeychainService()
        let key: SymmetricKey
        if let saved = keychain.getData(brokenOffKeyName) {
            key = SymmetricKey(data: saved)
        } else {
            key = SymmetricKey(size: .bits256)
            guard keychain.setData(key.withUnsafeBytes { Data($0) }, forKey: brokenOffKeyName) else { return nil }
        }
        return try? AES.GCM.seal(data, using: key).combined
    }

    private func savedResumeData(_ audiobookId: Int) -> Data? {
        guard let file = try? Data(contentsOf: brokenOffURL(audiobookId)), !file.isEmpty,
              let key = KeychainService().getData(Self.brokenOffKeyName),
              let box = try? AES.GCM.SealedBox(combined: file) else { return nil }
        return try? AES.GCM.open(box, using: SymmetricKey(data: key))
    }

    /// The system does not fail a download with anything else: the app crashes.
    private static func isResumeData(_ data: Data) -> Bool {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any]
    }

    private func forgetBrokenOff(_ audiobookId: Int) {
        try? FileManager.default.removeItem(at: brokenOffURL(audiobookId))
    }

    private var brokenOffBooks: [Int] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: downloadsDirectory.path)) ?? []
        return files.filter { $0.hasPrefix(Self.brokenOffPrefix) }.compactMap { Int($0.dropFirst(Self.brokenOffPrefix.count)) }.sorted()
    }

    /// The app is opened: what broke off goes on.
    func continueBrokenOff() {
        guard let api, api.isSignedIn, api.accountKey == account else { return }
        for id in brokenOffBooks {
            if case .downloading = downloads[id] { continue }
            if pendingMeta[id] == nil || localURL(for: id) != nil {
                forgetBrokenOff(id)
            } else {
                begin(id, api: api)
            }
        }
    }

    private func startTask(for audiobookId: Int, request: URLRequest) {
        // A cancel during the token check wins.
        guard case .downloading = downloads[audiobookId] else { return }

        let task: URLSessionDownloadTask
        let saved = resumeDataByBook.removeValue(forKey: audiobookId) ?? savedResumeData(audiobookId)
        forgetBrokenOff(audiobookId)
        if let saved, Self.isResumeData(saved) {
            // Go on where it stopped instead of restarting.
            task = session.downloadTask(withResumeData: saved)
            resumedTasks.insert(task.taskIdentifier)
        } else {
            task = session.downloadTask(with: request)
        }
        task.taskDescription = [String(audiobookId), account].compactMap { $0 }.joined(separator: "|")
        downloadTasks[audiobookId] = task
        task.resume()
    }

    func cancelDownload(audiobookId: Int) {
        // Cancel while producing resume data so a retried download can pick up
        // where it left off rather than starting over.
        let account = self.account
        downloadTasks[audiobookId]?.cancel { [weak self] resumeData in
            guard let resumeData else { return }
            DispatchQueue.main.async {
                guard let self, self.account == account else { return }
                self.resumeDataByBook[audiobookId] = resumeData
            }
        }
        downloadTasks.removeValue(forKey: audiobookId)
        removePendingMeta(audiobookId)
        forgetBrokenOff(audiobookId)
        downloads[audiobookId] = .notDownloaded
    }

    func removeDownload(audiobookId: Int) {
        if let url = localURL(for: audiobookId) {
            try? FileManager.default.removeItem(at: url)
        }
        downloads[audiobookId] = .notDownloaded
        cachedMeta.removeValue(forKey: audiobookId)
        resumeDataByBook.removeValue(forKey: audiobookId)
        forgetBrokenOff(audiobookId)
        saveMetadata()
    }

    /// Delete a downloaded file that turned out to be wrong (truncated, an
    /// error body, ended early during playback) and say why, so the book shows
    /// as failed rather than Downloaded and playback falls back to the stream.
    func invalidateDownload(audiobookId: Int, reason: String) {
        removeDownload(audiobookId: audiobookId)
        downloads[audiobookId] = .failed(message: reason)
        print("Removed invalid download for audiobook \(audiobookId): \(reason)")
    }

    func localURL(for audiobookId: Int) -> URL? {
        let fileURL = downloadsDirectory.appendingPathComponent("\(audiobookId).m4b")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            return fileURL
        }
        return nil
    }

    func isDownloaded(_ audiobookId: Int) -> Bool {
        if case .downloaded = downloads[audiobookId] {
            return true
        }
        return false
    }

    /// Update the cached position for a downloaded book.
    func updatePosition(audiobookId: Int, position: Int, completed: Int? = nil) {
        guard var meta = cachedMeta[audiobookId] else { return }
        meta.lastPosition = position
        if let completed { meta.completed = completed }
        cachedMeta[audiobookId] = meta
        saveMetadata()
    }

    /// Cache chapters for a downloaded book (called when chapters are loaded from API).
    func cacheChapters(audiobookId: Int, chapters: [Chapter]) {
        guard var meta = cachedMeta[audiobookId] else { return }
        guard meta.chapters == nil || meta.chapters?.isEmpty == true else { return }
        meta.chapters = chapters.map { CachedChapter(from: $0) }
        cachedMeta[audiobookId] = meta
        saveMetadata()
    }

    /// Returns Audiobook objects for all downloaded books using cached metadata.
    func downloadedAudiobooks() -> [Audiobook] {
        downloads.compactMap { (id, state) -> Audiobook? in
            guard case .downloaded = state else { return nil }
            return cachedMeta[id]?.toAudiobook()
        }
    }

    func totalDownloadSize() -> Int64 {
        Self.books(in: downloadsDirectory).values.reduce(0) { $0 + Self.fileSize(at: $1) }
    }

    /// Downloads of other people, or made with another address of the server.
    private var otherFolders: [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return contents.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && $0.lastPathComponent != Self.folderName(of: account)
        }
    }

    func otherDownloadsSize() -> Int64 {
        otherFolders.flatMap { Self.books(in: $0).values }.reduce(0) { $0 + Self.fileSize(at: $1) }
    }

    func removeOtherDownloads() {
        otherFolders.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    func clearAllDownloads() {
        for file in Self.books(in: downloadsDirectory).values {
            try? FileManager.default.removeItem(at: file)
        }

        downloads.removeAll()
        cachedMeta.removeAll()
        resumeDataByBook.removeAll()
        for id in brokenOffBooks {
            forgetBrokenOff(id)
            removePendingMeta(id)
        }
        saveMetadata()
        loadDownloadedFiles()
    }

    // MARK: - Integrity and freshness

    /// Check every downloaded file once per launch:
    /// 1. drop files that are not audio or are too small (error bodies saved
    ///    by builds that did not check the HTTP status), and files whose audio
    ///    is clearly shorter than the book (partial or part-1 downloads);
    /// 2. when online, re-download books whose file changed on the server
    ///    (replaced, or a multi-file book merged into one m4b).
    @MainActor
    func auditDownloads(online: Bool) async {
        let account = self.account
        for (id, state) in downloads {
            guard self.account == account else { return }
            guard case .downloaded(let fileURL) = state else { continue }
            let size = Self.fileSize(at: fileURL)
            let verdict = DownloadValidator.validateFile(
                size: size,
                expectedLength: nil,
                leadingBytes: Self.leadingBytes(of: fileURL)
            )
            if case .invalid(let reason) = verdict {
                invalidateDownload(audiobookId: id, reason: reason)
                continue
            }

            if let expected = cachedMeta[id]?.duration {
                let actual = await Self.audioDuration(of: fileURL)
                guard self.account == account else { return }
                if case .invalid(let reason) = DownloadValidator.validateDuration(actual: actual, expected: TimeInterval(expected)) {
                    invalidateDownload(audiobookId: id, reason: reason)
                    continue
                }
            }

            // Compared with the server that was signed in to at the start.
            guard online, let api, api.isSignedIn, api.accountKey == account else { continue }
            await refreshIfStale(audiobookId: id, localSize: size, api: api)
        }
    }

    @MainActor
    private func refreshIfStale(audiobookId: Int, localSize: Int64, api: SapphoAPI) async {
        let meta = cachedMeta[audiobookId]
        let account = self.account
        let book: Audiobook
        do {
            book = try await api.getAudiobook(id: audiobookId)
        } catch {
            return // offline or the book is gone; leave the file alone
        }

        var stale = false
        if book.fileSize != nil {
            stale = DownloadValidator.isStale(
                recordedServerSize: meta?.serverFileSize,
                localSize: localSize,
                currentServerSize: book.fileSize
            )
        } else if let info = try? await api.streamInfo(for: audiobookId) {
            if info.statusCode == 409 {
                stale = true // unmerged multi-file book: the local file is part 1 only
            } else if 200..<300 ~= info.statusCode {
                stale = DownloadValidator.isStale(
                    recordedETag: meta?.etag,
                    localSize: localSize,
                    streamETag: info.etag,
                    streamLength: info.contentLength
                )
            }
        }

        guard stale, self.account == account else { return }
        print("Server file changed for audiobook \(audiobookId); re-downloading")
        let chapters = meta?.chapters?.map { $0.toChapter() }
        removeDownload(audiobookId: audiobookId)
        download(audiobook: book.chapters == nil ? book.withChapters(chapters) : book)
    }

    /// Synchronous check with a book just fetched from the server (no extra
    /// request): if its `file_size` says the download is out of date, delete
    /// it and start a fresh download. Returns true when it was discarded.
    @discardableResult
    func discardIfStale(for book: Audiobook) -> Bool {
        guard let fileURL = localURL(for: book.id), book.fileSize != nil else { return false }
        let stale = DownloadValidator.isStale(
            recordedServerSize: cachedMeta[book.id]?.serverFileSize,
            localSize: Self.fileSize(at: fileURL),
            currentServerSize: book.fileSize
        )
        guard stale else { return false }
        let chapters = cachedMeta[book.id]?.chapters?.map { $0.toChapter() }
        removeDownload(audiobookId: book.id)
        download(audiobook: book.chapters == nil ? book.withChapters(chapters) : book)
        return true
    }

    static func fileSize(at url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func leadingBytes(of url: URL, count: Int = 16) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: count)) ?? Data()
    }

    static func audioDuration(of url: URL) async -> TimeInterval? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return nil }
        let seconds = duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    // MARK: - Metadata Persistence

    private func saveMetadata() {
        do {
            let data = try JSONEncoder().encode(Array(cachedMeta.values))
            try data.write(to: metadataURL, options: .atomic)
        } catch {
            print("Failed to save download metadata: \(error)")
        }
    }

    private func loadMetadata() {
        cachedMeta = Self.readMetadata(at: metadataURL)
        pendingMeta = Self.readMetadata(at: pendingMetadataURL)
    }

    private static func readMetadata(at url: URL) -> [Int: DownloadedBookMeta] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        do {
            let metas = try JSONDecoder().decode([DownloadedBookMeta].self, from: Data(contentsOf: url))
            return Dictionary(metas.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        } catch {
            print("Failed to load download metadata: \(error)")
            return [:]
        }
    }

    private func savePendingMetadata() {
        if let data = try? JSONEncoder().encode(Array(pendingMeta.values)) {
            try? data.write(to: pendingMetadataURL, options: .atomic)
        }
    }

    private func removePendingMeta(_ audiobookId: Int) {
        if pendingMeta.removeValue(forKey: audiobookId) != nil {
            savePendingMetadata()
        }
    }

    // MARK: - Private Methods

    private func loadDownloadedFiles() {
        for (audiobookId, file) in Self.books(in: downloadsDirectory) {
            downloads[audiobookId] = .downloaded(localURL: file)
        }
    }

    private static func books(in directory: URL) -> [Int: URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.reduce(into: [:]) { books, file in
            if let id = Int(file.deletingPathExtension().lastPathComponent) { books[id] = file }
        }
    }

    /// Main-thread completion bookkeeping, split out so the delegate method
    /// (which must move the file synchronously) stays readable.
    private func finishDownload(audiobookId: Int, destination: URL, etag: String?, bytes: Int64) {
        downloads[audiobookId] = .downloaded(localURL: destination)
        downloadTasks.removeValue(forKey: audiobookId)

        var meta = pendingMeta[audiobookId] ?? cachedMeta[audiobookId]
        meta?.etag = etag
        meta?.downloadedBytes = bytes
        if let meta {
            cachedMeta[audiobookId] = meta
            saveMetadata()
        }
        removePendingMeta(audiobookId)
        VoiceOver.announce("\(meta?.title ?? "Book") downloaded")
    }

    /// It can go on later, from where it is: now if the person wants to, or
    /// when the app is opened again.
    private func breakOff(audiobookId: Int, message: String, resumeData: Data?) {
        let meta = pendingMeta[audiobookId]
        failDownload(audiobookId: audiobookId, message: message)
        resumeDataByBook[audiobookId] = resumeData
        guard let meta else { return }
        pendingMeta[audiobookId] = meta
        savePendingMetadata()
        keepBrokenOff(audiobookId, resumeData)
    }

    /// Resume data holds the request, and with it the sign-in, so it is only
    /// written down encrypted. Without a key the download starts over.
    private func keepBrokenOff(_ audiobookId: Int, _ resumeData: Data?) {
        try? (resumeData.flatMap(Self.sealed) ?? Data()).write(
            to: brokenOffURL(audiobookId), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    /// What was saved of a download is of no use: once more from the beginning.
    /// False if this task did not begin with it.
    private func startsOver(_ task: URLSessionTask, audiobookId: Int) -> Bool {
        guard resumedTasks.remove(task.taskIdentifier) != nil, pendingMeta[audiobookId] != nil,
              let api, api.isSignedIn else { return false }
        downloadTasks.removeValue(forKey: audiobookId)
        begin(audiobookId, api: api)
        return true
    }

    private func failDownload(audiobookId: Int, message: String) {
        let title = (pendingMeta[audiobookId] ?? cachedMeta[audiobookId])?.title ?? "Book"
        VoiceOver.announce("\(title): download failed. \(message)")
        downloads[audiobookId] = .failed(message: message)
        downloadTasks.removeValue(forKey: audiobookId)
        removePendingMeta(audiobookId)
    }
}

// MARK: - URLSessionDownloadDelegate
extension DownloadManager: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let audiobookId = bookId(of: downloadTask) else { return }

        // The temp file is deleted when this method returns, so validate and
        // move it here, synchronously.
        let http = downloadTask.response as? HTTPURLResponse
        let size = Self.fileSize(at: location)
        var verdict = DownloadValidator.validateResponse(statusCode: http?.statusCode)
        if verdict.isValid {
            // Content-Length is the whole file only for a 200; a resumed 206
            // reports the remaining range.
            let expected: Int64? = http?.statusCode == 200 && downloadTask.countOfBytesExpectedToReceive > 0
                ? downloadTask.countOfBytesExpectedToReceive : nil
            verdict = DownloadValidator.validateFile(
                size: size,
                expectedLength: expected,
                leadingBytes: Self.leadingBytes(of: location)
            )
        }

        if !verdict.isValid, startsOver(downloadTask, audiobookId: audiobookId) { return }
        resumedTasks.remove(downloadTask.taskIdentifier)

        if case .invalid(var reason) = verdict {
            // Surface the server's own explanation when it sent one.
            if size < 4096, let data = try? Data(contentsOf: location),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let serverMessage = (object["error"] ?? object["message"]) as? String {
                reason += ": \(serverMessage)"
            }
            try? FileManager.default.removeItem(at: location)
            failDownload(audiobookId: audiobookId, message: reason)
            return
        }

        let destinationURL = downloadsDirectory.appendingPathComponent("\(audiobookId).m4b")
        let etag = http?.value(forHTTPHeaderField: "ETag")

        do {
            // Remove existing file if present
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }

            try FileManager.default.moveItem(at: location, to: destinationURL)

            finishDownload(audiobookId: audiobookId, destination: destinationURL, etag: etag, bytes: size)
        } catch {
            failDownload(audiobookId: audiobookId, message: error.localizedDescription)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        // Don't resurrect a download the user cancelled meanwhile.
        guard let audiobookId = bookId(of: downloadTask), downloadTasks[audiobookId] != nil else { return }

        let progress: Double
        if totalBytesExpectedToWrite > 0 {
            progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        } else {
            progress = -1
        }

        downloads[audiobookId] = .downloading(progress: progress)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error as NSError?, let audiobookId = bookId(of: task) else { return }

        let resumeData = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        if error.code == NSURLErrorCancelled {
            // User-initiated cancellation (cancelDownload) already reset the state to
            // .notDownloaded — don't overwrite it with .failed.
            guard error.userInfo[NSURLErrorBackgroundTaskCancelledReasonKey] != nil, pendingMeta[audiobookId] != nil else {
                resumedTasks.remove(task.taskIdentifier)
                return
            }
            // The system ended it, because the app was swiped away. This is the
            // next start, so it goes on.
            downloadTasks.removeValue(forKey: audiobookId)
            keepBrokenOff(audiobookId, resumeData)
            downloads[audiobookId] = .notDownloaded
            continueBrokenOff()
            return
        }

        if resumeData == nil, startsOver(task, audiobookId: audiobookId) { return }
        resumedTasks.remove(task.taskIdentifier)
        if error.domain == NSURLErrorDomain, Self.connectionErrors.contains(error.code) {
            breakOff(audiobookId: audiobookId, message: error.localizedDescription, resumeData: resumeData)
        } else {
            failDownload(audiobookId: audiobookId, message: error.localizedDescription)
            resumeDataByBook[audiobookId] = resumeData
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            self.backgroundCompletionHandler?()
            self.backgroundCompletionHandler = nil
        }
    }
}
