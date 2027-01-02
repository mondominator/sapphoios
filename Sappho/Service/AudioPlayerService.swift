import Foundation
import AVFoundation
import MediaPlayer

/// Holds NotificationCenter observer tokens and removes them when deallocated.
/// Lives outside the @MainActor service so its (nonisolated) deinit can run
/// the cleanup without touching main-actor-isolated state.
private final class NotificationTokenBag {
    private var tokens: [NSObjectProtocol] = []

    func add(_ token: NSObjectProtocol) {
        tokens.append(token)
    }

    deinit {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }
}

@MainActor
@Observable
class AudioPlayerService: NSObject {
    // MARK: - Public State
    var showFullPlayer: Bool = false
    var currentAudiobook: Audiobook?
    var currentChapter: Chapter?
    var isPlaying: Bool = false
    var position: TimeInterval = 0
    var duration: TimeInterval = 0
    /// Where VoiceOver's swipes on the position are heading, until that seek
    /// has landed.
    private(set) var steppedPosition: TimeInterval?
    @ObservationIgnored private var pendingSteps = 0
    var playbackSpeed: Float = 1.0
    /// Waiting for audio (a stream starting or stalled). Reflected in Now
    /// Playing so the lock screen and CarPlay don't show a running clock.
    var isBuffering: Bool = false {
        didSet {
            if isBuffering != oldValue { updateNowPlayingInfo() }
        }
    }
    var sleepTimerRemaining: TimeInterval?
    /// A user-facing playback problem (stream failed, file ended early). The
    /// player and mini player show it with a Retry button. Nil when healthy.
    var playbackError: String?

    // MARK: - Private Properties
    /// Not private for tests.
    var player: AVPlayer?
    private var playerItem: AVPlayerItem?
    private var timeObserver: Any?
    private var sleepTimer: Timer?
    /// Block-based KVO on the current item (status, buffering). Replaced
    /// whenever the item is, which drops the old observations with it.
    private var itemObservations: [NSKeyValueObservation] = []
    /// Notification observers scoped to the current item (failed / stalled).
    private var itemNotificationTokens: [NSObjectProtocol] = []
    /// One automatic rebuild per play request; a second failure is shown
    /// (and reset by Retry, resume or playing another book), so a server that
    /// keeps failing can't trap the player in a rebuild loop.
    private var hasRetriedCurrentItem = false
    /// Whether the current item plays a downloaded file rather than the stream.
    private var isPlayingLocalFile = false
    /// How the current item gets its audio, and from where (`StreamingPolicy`).
    private(set) var streamMode: StreamMode?
    private(set) var streamURL: URL?
    /// The network the stream choice is made for. Injectable for tests.
    var networkConditions: () -> NetworkConditions = { NetworkMonitor.shared.conditions }
    /// HLS failed for this play request in a way a reload can't fix: the rest
    /// of it uses `/stream`. Reset by the next play().
    private var hlsBlockedForCurrentPlay = false
    /// HLS reloads (file changed, token refreshed) in this play request.
    private var hlsReloads = 0
    private var isRecoveringHLS = false
    /// Books the server answered 415 for (not AAC in MP4), so they go
    /// straight to `/stream` next time. Cleared on logout.
    private var hlsUnsupportedBookIds: Set<Int> = []
    /// When playback was last paused, so a long-paused stream can be rebuilt
    /// with fresh auth headers before resuming.
    private var pausedAt: Date?
    /// A paused stream older than this is rebuilt on resume: its request
    /// headers carry the token from when it was created, and access tokens
    /// expire (7 days on the server), after which range requests get 401.
    private let staleStreamInterval: TimeInterval = 30 * 60
    private let progressStore = ProgressStore()
    /// The cover URL whose artwork download is in flight, so the periodic
    /// Now Playing refresh doesn't start another one every few seconds.
    private var artworkFetchKey: String?
    private var didStartRestore = false
    /// Notification observer tokens; removed automatically when the bag deallocates,
    /// so no main-actor-isolated cleanup is needed in deinit.
    private let notificationTokens = NotificationTokenBag()

    private var api: SapphoAPI?
    /// The place last sent, or taken over from the server.
    private var lastSyncPosition: Int = 0
    /// Set while the server has not said whether the listener went on with the
    /// book elsewhere. Until then it is asked before a place is sent.
    private var placeQuestion: PlaceQuestion?
    /// Counts the places that were picked, or taken over from the server. An
    /// answer to an earlier question says nothing about them.
    private var placeChanges = 0
    /// Counts loads, so what belonged to the book before is recognised.
    private var loads = 0
    private var seeksInFlight = 0
    /// Where a seek on its way is going.
    private var destination: TimeInterval?
    /// The place to save and send.
    private var place: TimeInterval { destination ?? position }
    /// Getting the player ready before playback (new item, rewind). Pausing
    /// cancels it.
    private var startTask: Task<Void, Never>?
    private var isStarting = false
    /// Waits for the last request about a place: they go out one by one.
    private var lastRequest: (() async -> Void)?
    /// The newest place per book; an older one that still waits is not sent.
    private var newestPlace: [Int: Int] = [:]
    /// When the server last refused a waiting place.
    private var refusedAt: [Int: Date] = [:]
    /// Sent, and not answered yet.
    private var placesOnTheirWay: [Int: Int] = [:]
    /// See `PlacePolicy.trustedPause`. Injectable for tests.
    var trustedPause = PlacePolicy.trustedPause
    /// How long to wait for the server's place. Injectable for tests.
    var answerDeadline: TimeInterval = 8
    /// For a place on its way: what is asked for next waits behind it.
    var sendDeadline: TimeInterval = 15
    private let syncThreshold: Int = 20 // Sync every 20 seconds (matching Android)
    private var lastSavePosition: Int = 0

    // Persistence keys
    private static let lastAudiobookIdKey = "lastPlayedAudiobookId"

    /// The book last played on this device, if any (saved, so it survives a
    /// relaunch; CarPlay offers it as Resume before anything is loaded).
    nonisolated static var lastPlayedAudiobookId: Int? {
        let id = UserDefaults.standard.integer(forKey: lastAudiobookIdKey)
        return id > 0 ? id : nil
    }
    private static let lastPositionKey = "lastPlayedPosition"
    private static let playbackSpeedKey = "playbackSpeed"

    // MARK: - Initialization

    private let activateSession: () throws -> Void

    init(activateSession: @escaping () throws -> Void = { try AVAudioSession.sharedInstance().setActive(true) }) {
        self.activateSession = activateSession
        super.init()
        let savedSpeed = UserDefaults.standard.float(forKey: Self.playbackSpeedKey)
        if savedSpeed > 0 {
            playbackSpeed = savedSpeed
        }
        setupAudioSession()
        setupRemoteCommands()
        setupInterruptionHandling()
    }

    private func setupAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(
                .playback,
                mode: .spokenAudio,
                policy: .longFormAudio,
                options: []
            )
        } catch {
            print("Failed to configure audio session: \(error)")
        }
    }

    /// Takes the audio from other apps, so only when a book is about to be
    /// heard: iOS also starts the app in the background, to look for
    /// notifications.
    private func takeAudio() {
        do {
            try activateSession()
        } catch {
            print("Failed to activate audio session: \(error)")
        }
    }

    func configure(api: SapphoAPI) {
        self.api = api
        account = api.accountKey
        api.onSignInChange { [weak self] in
            MainActor.assumeIsolated { self?.signInChanged() }
        }
        NetworkMonitor.shared.onReturn = { [weak self] in
            MainActor.assumeIsolated { self?.networkReturned() }
        }
        api.endSignedOutSessions()
    }

    /// Who is listening.
    @ObservationIgnored private var account: String?

    /// The sign-in expired, or somebody else signed in: the book does not play
    /// on, and its position waits for the person who listened to it. Logging
    /// out has stopped it before, see `prepareForLogout`.
    private func signInChanged() {
        let listener = account
        account = api?.accountKey
        refusedAt = [:]
        guard let audiobook = currentAudiobook, api?.isSignedIn != true || account != listener else { return }
        if let listener, place > 0, isPlaying {
            progressStore.savePending(account: listener, audiobookId: audiobook.id, position: Int(place))
        }
        stop(syncProgress: false)
    }

    // MARK: - Playback Controls

    /// Creates the player item (with auth headers for remote streams), registers
    /// buffering KVO, and creates the AVPlayer. Shared by play() and resume().
    /// Returns false if no stream URL could be determined.
    private func setUpPlayer(for audiobook: Audiobook) -> Bool {
        // A downloaded book plays its file; a stream is progressive or HLS
        // depending on the network and the data saver setting. Decided per
        // item, so a rebuild (failure, long pause) picks up a network change;
        // both modes share one timeline, so the position carries over.
        let localURL = DownloadManager.shared.localURL(for: audiobook.id)
        let mode = StreamingPolicy.mode(
            isDownloaded: localURL != nil,
            network: networkConditions(),
            dataSaver: UserDefaults.standard.bool(forKey: StreamingPolicy.dataSaverKey),
            codec: hlsUnsupportedBookIds.contains(audiobook.id) ? .unsupported : HLSCodecHint.from(filePath: audiobook.filePath),
            hlsBlocked: hlsBlockedForCurrentPlay
        )
        guard let streamURL = localURL ?? api?.streamURL(for: audiobook.id, mode: mode) else { return false }
        isPlayingLocalFile = localURL != nil
        self.streamMode = mode
        self.streamURL = streamURL

        // Create player item — use auth headers for remote streams. AVPlayer
        // sends them on every HLS request too (master, media playlists, init
        // and segments). The headers are read now, so a rebuild (see
        // rebuildCurrentItem) is the only way to give a long-lived stream a
        // refreshed token.
        let asset: AVURLAsset
        if isPlayingLocalFile {
            let type = DownloadedFileType.mimeType(leadingBytes: DownloadManager.leadingBytes(of: streamURL))
            asset = AVURLAsset(url: streamURL, options: type.map { [AVURLAssetOverrideMIMETypeKey: $0] })
        } else {
            let headers = api?.authHeaders ?? [:]
            asset = AVURLAsset(url: streamURL, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
        }
        let item = AVPlayerItem(asset: asset)
        // Spectral time-stretching keeps voices clean above 1x; the default
        // algorithm warbles noticeably on speech at 1.25x and up.
        item.audioTimePitchAlgorithm = .spectral
        item.preferredPeakBitRate = StreamingPolicy.preferredPeakBitRate(for: mode)
        playerItem = item
        observe(item)

        // Create player
        player = AVPlayer(playerItem: item)
        seeksInFlight = 0
        player?.allowsExternalPlayback = false // Force local decode + AirPlay audio routing (external playback fails with auth headers)

        return true
    }

    /// Watch the item for failure and buffering. Nothing used to observe
    /// `status` or the failed/stalled notifications, so a stream that 401'd or
    /// a server that went away left the UI saying "playing" at a frozen
    /// position with no error.
    private func observe(_ item: AVPlayerItem) {
        stopObservingItem()

        itemObservations = [
            item.observe(\.status, options: [.new]) { [weak self] item, _ in
                let status = item.status
                let error = item.error
                Task { @MainActor [weak self] in
                    guard let self, self.playerItem === item, status == .failed else { return }
                    self.handleItemFailure(error)
                }
            },
            item.observe(\.duration, options: [.new]) { [weak self] item, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.playerItem === item, let audiobook = self.currentAudiobook else { return }
                    // Only matters for a book the server has no length for.
                    let length = PositionMath.bookLength(stored: audiobook.duration, item: item.duration.seconds)
                    guard length > 0, length != self.duration else { return }
                    self.duration = length
                    self.updateNowPlayingInfo()
                }
            },
            item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] item, _ in
                let empty = item.isPlaybackBufferEmpty
                Task { @MainActor [weak self] in
                    guard let self, self.playerItem === item, empty else { return }
                    self.isBuffering = true
                }
            },
            item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] item, _ in
                let likely = item.isPlaybackLikelyToKeepUp
                Task { @MainActor [weak self] in
                    guard let self, self.playerItem === item, likely else { return }
                    self.isBuffering = false
                }
            }
        ]

        let center = NotificationCenter.default
        itemNotificationTokens = [
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                MainActor.assumeIsolated {
                    self?.handleItemFailure(error)
                }
            },
            center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // A stall is not a failure: AVPlayer resumes by itself
                    // once data arrives. Show it as buffering.
                    self?.isBuffering = true
                }
            }
        ]
    }

    /// Also forgets the length of the book before when this one has none.
    private func updateDuration(for audiobook: Audiobook) {
        duration = PositionMath.bookLength(stored: audiobook.duration, item: playerItem?.duration.seconds)
    }

    private func stopObservingItem() {
        itemObservations.forEach { $0.invalidate() }
        itemObservations = []
        itemNotificationTokens.forEach { NotificationCenter.default.removeObserver($0) }
        itemNotificationTokens = []
    }

    /// The item failed (network gone, 401 on an expired token, 404). Try once
    /// to rebuild it with a refreshed token at the current position; if that
    /// fails too, stop claiming to play and tell the user.
    private func handleItemFailure(_ error: Error?) {
        let wasPlaying = isPlaying
        isPlaying = false
        isBuffering = false
        updateNowPlayingInfo()
        if wasPlaying {
            pausedAt = Date()
            savePlaybackState()
        }
        print("Playback failed: \(String(describing: error))")

        // HLS has its own recovery: reload the master if the file changed or
        // the token expired, else continue on /stream at the same position.
        if streamMode?.isHLS == true {
            guard !isRecoveringHLS else { return }
            isRecoveringHLS = true
            let event = playerItem?.errorLog()?.events.last
            // The error event often has no URI; the access log names the
            // media playlist that was playing (`/hls/<version>/<variant>/`).
            let failedVersion = HLSRecoveryPolicy.fileVersion(inURI: event?.uri)
                ?? HLSRecoveryPolicy.fileVersion(inURI: playerItem?.accessLog()?.events.last?.uri)
            let failedStatus = HLSRecoveryPolicy.httpStatus(comment: event?.errorComment, code: event?.errorStatusCode)
            prepare { [self] in
                await recoverFromHLSFailure(failedVersion: failedVersion, failedStatusCode: failedStatus, andPlay: wasPlaying)
            }
            return
        }

        guard !hasRetriedCurrentItem else {
            playbackError = Self.describe(error, book: currentAudiobook)
            return
        }
        hasRetriedCurrentItem = true
        prepare { [self] in
            await rebuildCurrentItem(andPlay: wasPlaying)
        }
    }

    private static func describe(_ error: Error?, book: Audiobook?) -> String {
        let isNetworkError = (error as NSError?)?.domain == NSURLErrorDomain
        return LinkedServerPolicy.playbackFailureMessage(for: book, isNetworkError: isNetworkError)
    }

    /// AVPlayer failed on an HLS item. It does not expose the server's
    /// status or error body, so ask for the master playlist directly and
    /// decide: reload HLS (404 FILE_VERSION_CHANGED, expired token) or play
    /// `/stream` from the same position (415 HLS_UNSUPPORTED, anything else).
    private func recoverFromHLSFailure(failedVersion: String?, failedStatusCode: Int?, andPlay shouldPlay: Bool) async {
        guard let audiobook = currentAudiobook, let api else {
            isRecoveringHLS = false
            return
        }
        await api.ensureFreshToken()
        let probe = await api.probeHLSMaster(for: audiobook.id)
        guard currentAudiobook?.id == audiobook.id, !Task.isCancelled else {
            isRecoveringHLS = false
            return
        }

        if probe == .unsupported {
            hlsUnsupportedBookIds.insert(audiobook.id)
        }
        let action = HLSRecoveryPolicy.action(
            probe: probe,
            failedVersion: failedVersion,
            failedStatusCode: failedStatusCode,
            reloadsSoFar: hlsReloads
        )
        print("HLS failed (version \(failedVersion ?? "-"), status \(failedStatusCode.map(String.init) ?? "-"), probe \(probe)): \(action)")
        switch action {
        case .reloadHLS:
            hlsReloads += 1
        case .fallBackToProgressive:
            hlsBlockedForCurrentPlay = true
        }
        // The failed item's observers go with it in the rebuild; a failure of
        // the new item must be handled, not swallowed by the guard.
        isRecoveringHLS = false
        await rebuildCurrentItem(andPlay: shouldPlay, refreshToken: false)
    }

    /// Recreate the player item at the current position, with a token that
    /// has just been refreshed. Used after a failure and before resuming a
    /// stream that sat paused long enough for its token to expire.
    private func rebuildCurrentItem(andPlay shouldPlay: Bool, refreshToken: Bool = true) async {
        guard let audiobook = currentAudiobook else { return }
        let load = loads
        if refreshToken, DownloadManager.shared.localURL(for: audiobook.id) == nil {
            await api?.ensureFreshToken()
        }
        // The book may have changed while the token refreshed, or been paused.
        guard load == loads, !Task.isCancelled else { return }

        stopTimeObserver()
        player?.pause()
        guard setUpPlayer(for: audiobook) else {
            isPlaying = false
            updateNowPlayingInfo()
            return
        }
        updateDuration(for: audiobook)
        if place > 0 {
            await move(to: place)
        }
        guard load == loads else { return }
        startTimeObserver()
        if shouldPlay, !Task.isCancelled {
            player?.play()
            player?.rate = playbackSpeed
            isPlaying = true
            pausedAt = nil
        }
        updateNowPlayingInfo()
    }

    /// Retry after a playback error (the Retry button).
    func retryPlayback() {
        playbackError = nil
        takeAudio()
        hasRetriedCurrentItem = false
        askAfterLongPause()
        prepare { [self] in
            await rebuildCurrentItem(andPlay: true)
        }
    }

    func play(audiobook: Audiobook, startPosition: TimeInterval? = nil) async {
        // Play on the book that is already loaded continues it. Reloading
        // would seek to the caller's copy of the server position, which can be
        // an hour stale (the detail view fetched it when it opened), and the
        // next sync would then write that old position back to the server.
        if PlayRequestPolicy.shouldResumeLoadedBook(
            loadedBookId: currentAudiobook?.id,
            requestedBookId: audiobook.id,
            explicitStart: startPosition
        ) {
            guard !isPlaying else { return }
            // Still honour a newer place from another device in the caller's copy.
            if let place = newerPlace(in: audiobook, than: claim(on: audiobook.id, here: Int(position))) {
                let load = loads
                await takeOver(place, server: audiobook.progress)
                guard load == loads else { return }
                placeQuestion = PlaceQuestion(
                    claim: PlaceClaim(here: place, known: audiobook.progress?.position), startedAt: place
                )
            }
            resume()
            return
        }

        // Stop current playback. It saves the place of a book that plays.
        let untimed = untimedPlace(of: audiobook.id)
        stop()

        // Seek to the explicit start, else where this device left the book,
        // unless the caller's copy knows a newer place. That copy can be an old
        // one, so the server is asked either way (`refreshAfterImmediateStart`).
        var saved = savedClaim(on: audiobook.id, untimed: untimed)
        let newer = newerPlace(in: audiobook, than: saved)
        let seekPosition = startPosition
            ?? TimeInterval(newer ?? startingPoint(saved.here ?? 0, of: audiobook))

        // A download that no longer matches the server's file (replaced, or a
        // multi-file book since merged) must not be played; stream instead
        // while a fresh copy downloads.
        DownloadManager.shared.discardIfStale(for: audiobook)

        takeAudio()
        currentAudiobook = audiobook
        playbackError = nil
        hasRetriedCurrentItem = false
        hlsBlockedForCurrentPlay = false
        hlsReloads = 0
        isRecoveringHLS = false

        guard setUpPlayer(for: audiobook) else {
            print("Failed to get stream URL for audiobook \(audiobook.id)")
            return
        }

        updateDuration(for: audiobook)

        // Say what is playing before waiting on anything. Seeking a stream
        // has to wait for the server (an .m4b with its index at the end of
        // the file needs that index first), and on a slow link that can take
        // a while: Now Playing (phone, lock screen, CarPlay) should show the
        // book and "buffering" meanwhile, not the previous book or nothing.
        position = seekPosition
        isPlaying = true
        isBuffering = !isPlayingLocalFile
        pausedAt = nil
        // Nothing to send before some listening: this place may be an old one.
        lastSyncPosition = Int(seekPosition)
        if startPosition == nil {
            if let newer {
                keep(server: audiobook.progress)
                saved = PlaceClaim(here: newer, known: audiobook.progress?.position)
            }
            placeQuestion = PlaceQuestion(claim: saved, startedAt: Int(seekPosition))
        }
        updateNowPlayingInfo()

        let load = loads
        if seekPosition > 0 {
            await move(to: seekPosition)
        }
        // Stopped, or another book started, while the seek waited.
        guard load == loads else { return }

        // Start playback and apply user's speed setting (play() sets rate to
        // 1.0, so we must set playbackSpeed after) -- unless the listener
        // paused while the seek waited.
        if isPlaying {
            if StreamStartPolicy.startImmediately(isLocalFile: isPlayingLocalFile) {
                player?.playImmediately(atRate: playbackSpeed)
            } else {
                player?.play()
                player?.rate = playbackSpeed
            }
        }

        // Start time observer
        startTimeObserver()

        // Update now playing info
        updateNowPlayingInfo()

        // Load chapters if not already loaded
        if audiobook.chapters == nil || audiobook.chapters?.isEmpty == true {
            Task {
                do {
                    let chapters = try await api?.getChapters(audiobookId: audiobook.id)
                    // The fetch may complete after stop() or after another book
                    // started — don't resurrect a cleared/replaced book.
                    guard currentAudiobook?.id == audiobook.id else { return }
                    currentAudiobook = audiobook.withChapters(chapters)
                    // Cache chapters for offline playback
                    if let chapters = chapters {
                        DownloadManager.shared.cacheChapters(audiobookId: audiobook.id, chapters: chapters)
                    }
                } catch {
                    print("Failed to load chapters: \(error)")
                }
            }
        }
    }

    /// After a play that started from what the device already knew (CarPlay
    /// starts at once, without asking the server first), fetch the server's
    /// copy of the book in the background: pick up chapters, and a newer
    /// position from another device if the listener has barely started.
    func refreshAfterImmediateStart(audiobookId: Int, timeout: TimeInterval = 15) async {
        guard currentAudiobook?.id == audiobookId else { return }
        await askServer(timeout: timeout)
    }

    // MARK: - Listening on more than one device

    private struct PlaceQuestion {
        let claim: PlaceClaim
        /// Where the listener set off; nil once they must not be moved.
        var startedAt: Int?
    }

    /// Ask the server whether the listener went on with the book elsewhere,
    /// and go there. Without an answer the question stays, and is asked again
    /// with the next place that is due (`deliver`).
    private func askServer(timeout: TimeInterval? = nil) async {
        guard let id = currentAudiobook?.id, let api, NetworkMonitor.shared.isConnected else { return }
        let load = loads
        let changes = placeChanges
        guard let fresh = try? await Deadline.run(seconds: timeout ?? answerDeadline, { try await api.getAudiobook(id: id) }),
              load == loads else { return }

        if currentAudiobook?.chapters?.isEmpty ?? true, let chapters = fresh.chapters, !chapters.isEmpty {
            currentAudiobook = currentAudiobook?.withChapters(chapters)
            updateCurrentChapter()
        }
        // Picked another place meanwhile: that one counts.
        guard let question = placeQuestion, changes == placeChanges else { return }
        switch answer(to: question, position: Int(place), isPaused: !isPlaying, server: fresh) {
        case .stay:
            placeQuestion = nil
            if let account = api.accountKey {
                progressStore.serverHas(fresh.progress?.position ?? 0, account: account, audiobookId: id)
            }
        case .move(let place):
            await takeOver(place, server: fresh.progress)
        case .wait:
            break
        }
    }

    private func answer(to question: PlaceQuestion, position: Int, isPaused: Bool, server book: Audiobook) -> PlaceAnswer {
        PlacePolicy.answer(
            question.claim, startedAt: question.startedAt, position: position, isPaused: isPaused,
            server: book.progress, knownDuration: knownDuration(of: book)
        )
    }

    /// The place in a paused player may be an old one by now.
    private func askAfterLongPause() {
        guard let id = currentAudiobook?.id, !isPlaying,
              pausedAt.map({ Date().timeIntervalSince($0) > trustedPause }) ?? true else { return }
        placeQuestion = PlaceQuestion(claim: claim(on: id, here: Int(position)), startedAt: Int(position))
        // No sync of its own until the answer has had time to arrive.
        lastSyncPosition = Int(position)
    }

    private func claim(on audiobookId: Int, here: Int?) -> PlaceClaim {
        guard let account = api?.accountKey else { return PlaceClaim(here: here) }
        return PlaceClaim(
            here: here,
            isUnsent: progressStore.isUnsent(account: account, audiobookId: audiobookId),
            known: progressStore.knownServerPlace(account: account, audiobookId: audiobookId),
            pending: progressStore.pending(account: account)[audiobookId] ?? placesOnTheirWay[audiobookId]
        )
    }

    private func savedPlace(of audiobookId: Int) -> LocalProgress? {
        api?.accountKey.flatMap { progressStore.localProgress(account: $0, audiobookId: audiobookId) }
    }

    /// Builds before 1.0.1 kept only an untimed "last played" position.
    private func untimedPlace(of audiobookId: Int) -> Int? {
        let lastId = UserDefaults.standard.integer(forKey: Self.lastAudiobookIdKey)
        return lastId == audiobookId ? UserDefaults.standard.integer(forKey: Self.lastPositionKey) : nil
    }

    /// The claim on a book that is not loaded.
    private func savedClaim(on audiobookId: Int, untimed: Int?) -> PlaceClaim {
        let saved = savedPlace(of: audiobookId)
        var result = claim(on: audiobookId, here: saved?.position ?? untimed)
        if saved == nil, untimed != nil { result.isUnsent = true }
        return result
    }

    /// The place in a copy of the book, if the listener got there elsewhere.
    /// The copy has no more than its time to tell how old it is, so this is
    /// only where to begin while the server is asked.
    private func newerPlace(in audiobook: Audiobook, than claim: PlaceClaim) -> Int? {
        guard let progress = audiobook.progress else { return nil }
        if let here = claim.here {
            if claim.ours.contains(where: { PlacePolicy.isSame($0, progress.position) }) { return nil }
            let newest = ProgressReconciler.resolve(
                serverPosition: progress.position,
                serverUpdatedAt: progress.updatedAt,
                local: savedPlace(of: audiobook.id).map { LocalProgress(position: here, updatedAt: $0.updatedAt) },
                untimedLocal: here
            )
            if newest == here { return nil }
        }
        let place = PlacePolicy.place(claim, server: progress, knownDuration: knownDuration(of: audiobook))
        return place == claim.here ? nil : startingPoint(place, of: audiobook)
    }

    private func startingPoint(_ position: Int, of audiobook: Audiobook) -> Int {
        ReplayPolicy.startPosition(
            position,
            completed: audiobook.progress?.isCompleted == true,
            knownDuration: knownDuration(of: audiobook)
        )
    }

    private func knownDuration(of audiobook: Audiobook) -> TimeInterval? {
        PlaybackCompletionPolicy.knownDuration(bookDuration: audiobook.duration, chapters: audiobook.chapters)
    }

    /// Go to a place that came from the server.
    private func takeOver(_ place: Int, server: Progress?) async {
        guard let id = currentAudiobook?.id else { return }
        placeChanges += 1
        placeQuestion = nil
        lastSyncPosition = place
        position = TimeInterval(place)
        destination = nil
        // What still waits here is over.
        _ = newPlace(of: id)
        if let account = api?.accountKey { progressStore.removePending(account: account, audiobookId: id) }
        keep(server: server)
        await move(to: TimeInterval(place))
    }

    /// Save the current place as one the server has had since `server`'s time.
    private func keep(server: Progress?) {
        guard let id = currentAudiobook?.id else { return }
        if let account = api?.accountKey {
            progressStore.serverHas(server?.position ?? 0, account: account, audiobookId: id)
        }
        savePlaybackState(at: ProgressReconciler.parseServerTimestamp(server?.updatedAt) ?? Date())
    }

    // MARK: - Pause and resume

    func pause() {
        wasPlayingBeforeInterruption = false
        player?.pause()
        playbackStopped()
    }

    /// Paused by the listener, a call or a disconnected device. Nothing is
    /// recorded when it was paused already.
    private func playbackStopped() {
        cancelStart()
        let wasPlaying = isPlaying
        isPlaying = false
        if wasPlaying {
            pausedAt = Date()
            recordPlace()
        }
        updateNowPlayingInfo()
    }

    private func cancelStart() {
        startTask?.cancel()
        startTask = nil
        isStarting = false
    }

    /// Runs what has to happen before playback, and asks the server about the
    /// place once it plays.
    private func prepare(_ work: @escaping @MainActor () async -> Void) {
        cancelStart()
        isStarting = true
        startTask = Task {
            await work()
            guard !Task.isCancelled else { return }
            isStarting = false
            if placeQuestion != nil { await askServer() }
        }
    }

    func resume() {
        start(rewinding: true)
    }

    private func start(rewinding: Bool) {
        guard currentAudiobook != nil else { return }
        if isPlaying {
            // Only if the player stopped without saying so.
            if !isStarting, seeksInFlight == 0, player?.rate == 0 { startPlayer() }
            return
        }
        wasPlayingBeforeInterruption = false
        askAfterLongPause()
        playbackError = nil
        takeAudio()

        // A stream paused long enough may carry an expired token in its
        // request headers; rebuild it with a fresh one before playing. There
        // is no player at all after a relaunch.
        let streamWentStale = !isPlayingLocalFile
            && pausedAt.map { Date().timeIntervalSince($0) > staleStreamInterval } == true
        let needsItem = player == nil || streamWentStale || playerItem?.status == .failed
        pausedAt = nil
        isPlaying = true

        // Apply rewind-on-resume setting
        let rewindSeconds = TimeInterval(UserDefaults.standard.integer(forKey: "rewindOnResume"))
        if needsItem {
            let hadPlayer = player != nil
            prepare { [self] in
                await rebuildCurrentItem(andPlay: true, refreshToken: hadPlayer)
            }
        } else if rewinding, rewindSeconds > 0, position > rewindSeconds {
            let newPosition = position - rewindSeconds
            placeQuestion?.startedAt? -= Int(rewindSeconds)
            prepare { [self] in
                await move(to: newPosition)
                if !Task.isCancelled { startPlayer() }
            }
        } else {
            startPlayer()
            prepare {}
        }
        updateNowPlayingInfo()
    }

    private func startPlayer() {
        player?.play()
        player?.rate = playbackSpeed
        updateNowPlayingInfo()
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func stop(syncProgress: Bool = true) {
        if syncProgress, isPlaying {
            recordPlace()
        }
        cancelStart()
        loads += 1
        placeChanges += 1
        placeQuestion = nil
        seeksInFlight = 0
        destination = nil
        wasPlayingBeforeInterruption = false

        player?.pause()
        stopTimeObserver()
        stopObservingItem()

        player = nil
        playerItem = nil
        streamMode = nil
        streamURL = nil
        currentAudiobook = nil
        currentChapter = nil
        isPlaying = false
        steppedPosition = nil
        position = 0
        duration = 0
        playbackError = nil
        isBuffering = false
        pausedAt = nil

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

        UserDefaults.standard.removeObject(forKey: Self.lastAudiobookIdKey)
        UserDefaults.standard.removeObject(forKey: Self.lastPositionKey)
    }

    /// Go to a place the listener picked. It counts from now on, whatever
    /// happened elsewhere.
    func seek(to time: TimeInterval) async {
        placeChanges += 1
        placeQuestion = nil
        let isHere = await move(to: time)
        if isHere, !isPlaying { recordPlace() }
    }

    /// False when the book was stopped or replaced meanwhile.
    @discardableResult
    private func move(to time: TimeInterval) async -> Bool {
        let load = loads
        let seeking = player
        seeksInFlight += 1
        destination = time
        let cmTime = CMTime(seconds: time, preferredTimescale: 1000)
        // Exact in every mode, so a position resumes at the same spot on
        // progressive and HLS (see SeekPolicy).
        await player?.seek(to: cmTime, toleranceBefore: SeekPolicy.toleranceBefore, toleranceAfter: SeekPolicy.toleranceAfter)
        guard load == loads else { return false }
        if player === seeking { seeksInFlight -= 1 }
        if destination == time { destination = nil }
        position = time
        updateNowPlayingInfo()
        updateCurrentChapter(afterSeek: true)
        return true
    }

    /// A skip goes on from a place, it does not pick one: after a long pause
    /// the server is asked first.
    private func skip(to target: TimeInterval) {
        if placeQuestion?.startedAt == nil { askAfterLongPause() }
        placeQuestion?.startedAt? += Int(target - place)
        Task {
            let isHere = await move(to: target)
            if isHere, !isPlaying { recordPlace() }
        }
    }

    /// One VoiceOver swipe on the position of the book, or of the chapter that
    /// starts at `start`. Quick swipes add up: each starts where the last one
    /// is heading and not where the player still is.
    func stepPosition(forward: Bool, start: TimeInterval = 0, length: TimeInterval) {
        let current = steppedPosition ?? position
        guard let target = SpokenText.seekTarget(from: current - start, duration: length, forward: forward) else { return }
        steppedPosition = start + target
        pendingSteps += 1
        Task {
            await seek(to: start + target)
            pendingSteps -= 1
            if pendingSteps == 0 { steppedPosition = nil }
        }
    }

    func skipForward(seconds: TimeInterval = 30) {
        skip(to: PositionMath.skipForwardTarget(from: place, seconds: seconds, bookLength: duration))
    }

    func skipBackward(seconds: TimeInterval = 15) {
        skip(to: max(place - seconds, 0))
    }

    func setPlaybackSpeed(_ speed: Float) {
        playbackSpeed = speed
        UserDefaults.standard.set(speed, forKey: Self.playbackSpeedKey)
        if isPlaying {
            player?.rate = speed
        }
        updateNowPlayingInfo()
    }

    func jumpToChapter(_ chapter: Chapter) {
        Task {
            await seek(to: chapter.startTime)
        }
    }

    // MARK: - Sleep Timer

    var sleepAtEndOfChapter = false

    func setSleepTimer(minutes: Int) {
        cancelSleepTimer()
        sleepTimerRemaining = TimeInterval(minutes * 60)

        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            // Timer is scheduled from the main actor, so it fires on the main run loop.
            MainActor.assumeIsolated {
                guard let self = self else { return }
                if let remaining = self.sleepTimerRemaining {
                    if remaining <= 1 {
                        self.pause()
                        self.cancelSleepTimer()
                    } else {
                        self.sleepTimerRemaining = remaining - 1
                    }
                }
            }
        }
    }

    func setSleepTimerEndOfChapter() {
        cancelSleepTimer()
        sleepAtEndOfChapter = true
        sleepTimerRemaining = -1 // sentinel value to indicate active but chapter-based
    }

    func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerRemaining = nil
        sleepAtEndOfChapter = false
    }

    // MARK: - State Persistence

    /// Save the place here and on the server. Only for news (somebody listened,
    /// or moved): a paused player's place was sent when it was paused, and since
    /// then the listener may have gone on with the book on another device.
    private func recordPlace() {
        lastSyncPosition = Int(place)
        syncProgressToServer()
        savePlaybackState()
    }

    private func savePlaybackState(at date: Date = Date()) {
        guard let audiobook = currentAudiobook else {
            UserDefaults.standard.removeObject(forKey: Self.lastAudiobookIdKey)
            UserDefaults.standard.removeObject(forKey: Self.lastPositionKey)
            return
        }
        let pos = Int(place)
        UserDefaults.standard.set(audiobook.id, forKey: Self.lastAudiobookIdKey)
        UserDefaults.standard.set(pos, forKey: Self.lastPositionKey)
        if let account = api?.accountKey {
            progressStore.saveLocal(account: account, audiobookId: audiobook.id, position: pos, at: date)
        }

        // Keep downloaded book metadata in sync
        DownloadManager.shared.updatePosition(audiobookId: audiobook.id, position: pos)
    }

    /// Restore last played audiobook on app launch. Call after configure(api:).
    func restoreLastPlayed() async {
        // Called from the phone UI and from CarPlay (whichever comes up
        // first; with the phone locked, the SwiftUI scene may never appear).
        guard !didStartRestore else { return }
        didStartRestore = true
        if let account = api?.accountKey {
            progressStore.queueUnsent(account: account)
            syncPendingProgress()
        }
        let audiobookId = UserDefaults.standard.integer(forKey: Self.lastAudiobookIdKey)
        guard audiobookId > 0, let api = api else { return }

        // A downloaded book is restored from its saved metadata at once, so
        // the mini player, lock screen and CarPlay have it without waiting on
        // the server (which, on a slow link, could take a minute to answer).
        if let cached = DownloadManager.shared.cachedMeta[audiobookId]?.toAudiobook(),
           currentAudiobook == nil, player == nil {
            currentAudiobook = cached
            let local = api.accountKey.flatMap { progressStore.localProgress(account: $0, audiobookId: audiobookId) }
            let saved = UserDefaults.standard.integer(forKey: Self.lastPositionKey)
            position = TimeInterval(local?.position ?? max(saved, cached.progress?.position ?? 0))
            lastSyncPosition = Int(position)
            updateDuration(for: cached)
            updateCurrentChapter()
        }

        let restoredPosition = position
        let audiobook: Audiobook
        let fetchedFromServer: Bool
        do {
            audiobook = try await Deadline.run(seconds: 15) { try await api.getAudiobook(id: audiobookId) }
            fetchedFromServer = true
        } catch {
            // Offline cold start: a downloaded book can still be restored from
            // its cached metadata, so the mini player and lock screen work.
            guard let cached = DownloadManager.shared.cachedMeta[audiobookId]?.toAudiobook() else {
                print("Failed to restore last played: \(error)")
                return
            }
            audiobook = cached
            fetchedFromServer = false
        }

        // Something else may have started playing while we waited.
        guard currentAudiobook == nil || currentAudiobook?.id == audiobookId, player == nil else { return }

        currentAudiobook = audiobook
        if position != restoredPosition {
            // Skipped or picked a place meanwhile.
        } else if fetchedFromServer {
            let claim = savedClaim(on: audiobookId, untimed: untimedPlace(of: audiobookId))
            // A finish that the server still has to hear of counts over its place.
            let isFinished = api.accountKey.map {
                progressStore.pendingFinish(account: $0, audiobookId: audiobookId) != nil && PendingFinishPolicy.shouldSend(
                    known: claim.known, server: audiobook.progress, knownDuration: knownDuration(of: audiobook)
                )
            } ?? false
            let place = isFinished ? claim.here ?? 0
                : PlacePolicy.place(claim, server: audiobook.progress, knownDuration: knownDuration(of: audiobook))
            position = TimeInterval(startingPoint(place, of: audiobook))
            if place != claim.here {
                // What still waits here is over.
                if claim.here != nil, let account = api.accountKey {
                    progressStore.removePending(account: account, audiobookId: audiobookId)
                }
                keep(server: audiobook.progress)
            }
        } else {
            // Cached metadata has no server timestamp; this device's saved
            // position is the best we have.
            let local = api.accountKey.flatMap { progressStore.localProgress(account: $0, audiobookId: audiobookId) }
            let saved = UserDefaults.standard.integer(forKey: Self.lastPositionKey)
            position = TimeInterval(local?.position ?? max(saved, audiobook.progress?.position ?? 0))
        }
        lastSyncPosition = Int(position)
        updateDuration(for: audiobook)
        updateCurrentChapter()

        // Load chapters
        guard fetchedFromServer else { return }
        if let chapters = try? await api.getChapters(audiobookId: audiobookId),
           currentAudiobook?.id == audiobookId {
            currentAudiobook = audiobook.withChapters(chapters)
            updateCurrentChapter()
        }
    }

    // MARK: - Private Methods

    private func startTimeObserver() {
        stopTimeObserver()
        let currentItem = playerItem
        let interval = CMTime(seconds: 0.5, preferredTimescale: 1000)
        timeObserver = player?.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            // Callback queue is explicitly .main, so it's safe to assume main-actor isolation.
            MainActor.assumeIsolated {
                // During a seek the time is the one before it.
                guard let self = self, self.playerItem === currentItem, self.seeksInFlight == 0 else { return }
                self.position = time.seconds
                self.updateCurrentChapter()
                // Paused, this only reports a seek, which `seek` takes care of.
                guard self.isPlaying else { return }
                self.checkProgressSync()
                // Save to UserDefaults and refresh Now Playing info every ~5 seconds
                let currentPos = Int(time.seconds)
                if abs(currentPos - self.lastSavePosition) >= 5 {
                    self.savePlaybackState()
                    self.updateNowPlayingInfo()
                    self.lastSavePosition = currentPos
                }
            }
        }
    }

    private func stopTimeObserver() {
        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }
    }

    /// What to call the current chapter, also when it has no title.
    var currentChapterTitle: String? {
        currentChapter.map { (currentAudiobook?.chapters ?? []).title(of: $0) }
    }

    private func updateCurrentChapter(afterSeek: Bool = false) {
        guard let chapters = currentAudiobook?.chapters else { return }
        let previousChapter = currentChapter
        currentChapter = ChapterPolicy.chapter(at: position, in: chapters)
        // End-of-chapter sleep: pause when the chapter was heard to its end.
        // Going to another one is not that.
        if sleepAtEndOfChapter, isPlaying, !afterSeek,
           ChapterPolicy.hasEnded(previousChapter, now: currentChapter) {
            pause()
            cancelSleepTimer()
        }
    }

    private func checkProgressSync() {
        let currentPosition = Int(position)
        if abs(currentPosition - lastSyncPosition) >= syncThreshold {
            syncProgressToServer()
            lastSyncPosition = currentPosition
        }
    }

    /// A place on its way to the server.
    private struct PlaceSave {
        let audiobookId: Int
        let account: String
        let position: Int
        let state: String
        let question: PlaceQuestion?
        let changes: Int
        let number: Int
    }

    private func currentPlace(account: String, state: String) -> PlaceSave? {
        currentAudiobook.map {
            PlaceSave(
                audiobookId: $0.id, account: account, position: Int(place), state: state,
                question: placeQuestion, changes: placeChanges, number: newPlace(of: $0.id)
            )
        }
    }

    private func newPlace(of audiobookId: Int) -> Int {
        newestPlace[audiobookId, default: 0] += 1
        return newestPlace[audiobookId, default: 0]
    }

    /// Requests about places go out one by one: an older place must not arrive
    /// after a newer one, or after the book was finished or cleared.
    @discardableResult
    private func inOrder<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) -> Task<T, Error> {
        let before = lastRequest
        let task = Task {
            await before?()
            return try await work()
        }
        lastRequest = { _ = try? await task.value }
        return task
    }

    /// One that is given up waits in the queue, and may have arrived
    /// (`PlaceClaim.pending`).
    private func briefly<T>(
        _ api: SapphoAPI, account: String, _ work: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        try await Deadline.run(seconds: sendDeadline) { try await api.asOneJob(account: account, work) }
    }

    private func syncProgressToServer() {
        // Capture the account now: if this request fails after a logout, the
        // retry entry must belong to the account that made it, never to
        // whoever signs in next.
        guard let api, let account = api.accountKey,
              let save = currentPlace(account: account, state: isPlaying ? "playing" : "paused") else { return }
        inOrder { await self.send(save, api: api) }
    }

    private func send(_ save: PlaceSave, api: SapphoAPI) async {
        let id = save.audiobookId
        guard newestPlace[id] == save.number else { return }
        defer { placesOnTheirWay[id] = nil }
        do {
            let (answer, book) = try await briefly(api, account: save.account) {
                try await self.deliver(save, api: api)
            }
            let isNewest = newestPlace[id] == save.number
            let isCurrent = currentAudiobook?.id == id && placeChanges == save.changes
            if isNewest, answer != .wait { progressStore.removePending(account: save.account, audiobookId: id) }
            switch answer {
            case .stay:
                // The server ignores the first seconds.
                if save.position >= PlacePolicy.firstSavedPlace {
                    progressStore.serverHas(save.position, account: save.account, audiobookId: id)
                }
                if isCurrent { placeQuestion = nil }
            case .move(let place):
                if isCurrent {
                    await takeOver(place, server: book?.progress)
                } else if isNewest, currentAudiobook?.id != id {
                    keep(place, of: id, account: save.account, server: book?.progress)
                }
            case .wait:
                if isNewest { progressStore.savePending(account: save.account, audiobookId: id, position: save.position) }
            }
            // The server is there again: the rest of the queue can go too.
            if progressStore.pending(account: save.account).keys.contains(where: { $0 != id }) { syncPendingProgress() }
        } catch {
            guard newestPlace[id] == save.number else { return }
            // Queue for later retry
            progressStore.savePending(account: save.account, audiobookId: id, position: save.position)
            if currentAudiobook?.id == id, placeQuestion == nil {
                placeQuestion = PlaceQuestion(claim: claim(on: id, here: save.position), startedAt: nil)
            }
            print("Failed to sync progress (queued for retry): \(error)")
        }
    }

    /// Asks the server about the place first if nothing has confirmed it yet,
    /// and sends it only when it may be overwritten.
    private func deliver(_ save: PlaceSave, api: SapphoAPI) async throws -> (PlaceAnswer, Audiobook?) {
        let id = save.audiobookId
        // These change the place, so they go first.
        var asked = save.question
        if try await sendPendingReset(of: id, account: save.account, api: api, adopts: false) == .wentOnElsewhere, asked == nil {
            let known = progressStore.knownServerPlace(account: save.account, audiobookId: id)
            asked = PlaceQuestion(claim: PlaceClaim(here: save.position, isUnsent: true, known: known), startedAt: 0)
            if currentAudiobook?.id == id { placeQuestion = asked }
        }
        try await sendPendingFinish(of: id, account: save.account, api: api)
        let isConfirmed = currentAudiobook?.id == id && placeQuestion == nil && placeChanges == save.changes
        var book: Audiobook?
        if let question = asked, !isConfirmed {
            let fresh = try await Deadline.run(seconds: answerDeadline) { try await api.getAudiobook(id: id) }
            // Where they are by now.
            let isLoaded = currentAudiobook?.id == id
            let place = answer(
                to: question, position: isLoaded ? Int(self.place) : save.position,
                isPaused: !isLoaded || !isPlaying, server: fresh
            )
            guard place == .stay else { return (place, fresh) }
            book = fresh
        }
        placesOnTheirWay[id] = save.position
        try await api.updateProgress(audiobookId: id, position: save.position, state: save.state)
        return (.stay, book)
    }

    /// The same as `takeOver`, for a book that is not loaded.
    private func keep(_ place: Int, of audiobookId: Int, account: String, server: Progress?) {
        progressStore.serverHas(server?.position ?? 0, account: account, audiobookId: audiobookId)
        progressStore.saveLocal(
            account: account, audiobookId: audiobookId, position: place,
            at: ProgressReconciler.parseServerTimestamp(server?.updatedAt) ?? Date()
        )
        DownloadManager.shared.updatePosition(audiobookId: audiobookId, position: place)
    }

    /// Send the current position and wait for it (bounded), for logout: the
    /// request has to go out while the session still exists.
    private func syncProgressNow(wasListening: Bool, timeout: TimeInterval = 5) async {
        guard let id = currentAudiobook?.id, let api, let account = api.accountKey else { return }
        guard wasListening || progressStore.pending(account: account)[id] != nil else { return }
        // A place that still waits is an older one, like the rest of the queue.
        if !wasListening, placeQuestion == nil {
            placeQuestion = PlaceQuestion(claim: claim(on: id, here: Int(position)), startedAt: Int(position))
        }
        guard let save = currentPlace(account: account, state: "stopped") else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.send(save, api: api) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            }
            await group.next()
            group.cancelAll()
        }
    }

    // MARK: - Pending Sync Queue

    /// Flush any progress updates that failed to sync while offline, for the
    /// signed-in account only. Called when the app is opened, when the network
    /// returns and when another place got through.
    func syncPendingProgress() {
        guard let api, let account = api.accountKey else { return }
        progressStore.migrateLegacyPending(to: account)
        for audiobookId in progressStore.pending(account: account).keys {
            inOrder { await self.sendPending(of: audiobookId, account: account, api: api) }
        }
    }

    /// For logout: the place here, and what still waits for the server.
    private func sendEverything(wasListening: Bool) async {
        await syncProgressNow(wasListening: wasListening)
        syncPendingProgress()
        await lastRequest?()
    }

    private func networkReturned() {
        api?.endSignedOutSessions()
        syncPendingProgress()
        if placeQuestion != nil { Task { await askServer() } }
    }

    /// Listening done on another device since must not be erased by a phone
    /// reconnecting with an hours-old position, so the server is asked first.
    private func sendPending(of audiobookId: Int, account: String, api: SapphoAPI) async {
        // It may refuse again, so not with every place that gets through.
        if let refused = refusedAt[audiobookId], Date().timeIntervalSince(refused) < 60 { return }
        // The place the listener set off from decides, not the one that waits.
        if currentAudiobook?.id == audiobookId, placeQuestion != nil {
            await askServer()
            guard placeQuestion == nil else { return }
        }
        // Logged out (or switched account) meanwhile, or sent already.
        guard api.isSignedIn, api.accountKey == account,
              let position = progressStore.pending(account: account)[audiobookId] else { return }
        let changes = placeChanges
        let placeBefore = self.place
        var isGone = false
        do {
            try await briefly(api, account: account) {
                try await self.sendPendingReset(of: audiobookId, account: account, api: api, adopts: true)
                try await self.sendPendingFinish(of: audiobookId, account: account, api: api)
                // 0 is a finish with nothing heard since.
                guard position > 0 else { return }
                let book = try await api.getAudiobook(id: audiobookId)
                // Given up meanwhile for a place from elsewhere, or a newer one waits.
                guard self.progressStore.pending(account: account)[audiobookId] == position else { return }
                let server = book.progress?.position ?? 0
                let known = self.progressStore.knownServerPlace(account: account, audiobookId: audiobookId)
                let isUnsent = self.progressStore.isUnsent(account: account, audiobookId: audiobookId)
                let claim = PlaceClaim(here: position, isUnsent: isUnsent, known: known, pending: position)
                let place = PlacePolicy.place(claim, server: book.progress, knownDuration: self.knownDuration(of: book))
                if place == position {
                    // Forward only, unless nothing has happened elsewhere.
                    let isUnchanged = known.map { PlacePolicy.isSame($0, server) } ?? false
                    try await api.updateProgress(audiobookId: audiobookId, position: position, state: "paused", isReplay: !isUnchanged)
                    self.progressStore.serverHas(position, account: account, audiobookId: audiobookId)
                } else if self.currentAudiobook?.id != audiobookId {
                    self.keep(place, of: audiobookId, account: account, server: book.progress)
                } else if !isUnsent, !self.isPlaying, self.placeChanges == changes, self.place == placeBefore {
                    await self.takeOver(place, server: book.progress)
                }
            }
            print("Synced pending progress for audiobook \(audiobookId) at \(position)s")
        } catch let error as APIError {
            // Distinguish "cannot reach the server yet" from "the server
            // answered, and the answer will never change".
            //
            // 404/410 mean the book is gone, so the entry can never
            // succeed; drop it rather than retry it forever (a book
            // removed and re-added under a new id once kept the phone
            // posting to the dead id indefinitely). Anything else
            // (including 401, which the API layer refreshes) stays
            // queued for the next attempt.
            guard case let .httpError(statusCode, _, _) = error else { return }
            guard statusCode == 404 || statusCode == 410 else {
                refusedAt[audiobookId] = Date()
                return
            }
            isGone = true
            print("Dropped pending progress for audiobook \(audiobookId): server returned \(statusCode)")
        } catch {
            return // Still offline — will retry next time
        }
        // Finished or cleared again meanwhile: that waits on.
        if progressStore.pending(account: account)[audiobookId] == position, isGone || !hasPendingChange(audiobookId, account: account) {
            progressStore.removePending(account: account, audiobookId: audiobookId)
        }
    }

    private func hasPendingChange(_ audiobookId: Int, account: String) -> Bool {
        progressStore.pendingFinish(account: account, audiobookId: audiobookId) != nil
            || progressStore.pendingReset(account: account, audiobookId: audiobookId) != nil
    }

    /// The same as `sendPendingFinish`, for a book that was cleared or is not
    /// finished after all. With `adopts` the book goes to the server's place,
    /// if nothing was heard of it since.
    @discardableResult
    private func sendPendingReset(of audiobookId: Int, account: String, api: SapphoAPI, adopts: Bool) async throws -> ResetResult {
        guard let reset = progressStore.pendingReset(account: account, audiobookId: audiobookId) else { return .done }
        let book = try await api.getAudiobook(id: audiobookId)
        guard progressStore.pendingReset(account: account, audiobookId: audiobookId) == reset else { return .done }
        var place = book.progress
        let changes = placeChanges
        // Heard to its end here, and the server never heard of the finish.
        // Left at that place the book would only finish again.
        let isAtEnd = reset.kind == .notFinished && book.progress.map { server in
            !server.isCompleted && reset.ours.contains { PlacePolicy.isSame($0, server.position) }
                && PlaybackCompletionPolicy.isGenuineEnd(position: TimeInterval(server.position), knownDuration: knownDuration(of: book))
        } ?? false
        let isSent = isAtEnd || reset.shouldSend(server: book.progress)
        if isSent {
            switch reset.kind {
            case .notFinished where isAtEnd, .clear:
                try await api.clearProgress(audiobookId: audiobookId)
                place = nil
                progressStore.serverHas(0, account: account, audiobookId: audiobookId)
            case .notFinished:
                place = try await api.markNotFinished(audiobookId: audiobookId)
                // Nobody here knew that place, so it only gives way to a further one.
                progressStore.setServerPlace(nil, account: account, audiobookId: audiobookId)
            }
        }
        guard progressStore.pendingReset(account: account, audiobookId: audiobookId) == reset else { return .done }
        let heardSince = progressStore.pending(account: account)[audiobookId] ?? 0
        progressStore.removePending(account: account, audiobookId: audiobookId)
        if heardSince > 0 {
            progressStore.savePending(account: account, audiobookId: audiobookId, position: heardSince)
        } else if adopts, currentAudiobook?.id != audiobookId {
            keep(place?.position ?? 0, of: audiobookId, account: account, server: place)
        } else if adopts, !isPlaying, placeQuestion == nil, placeChanges == changes {
            await takeOver(place?.position ?? 0, server: place)
        }
        return isSent || (book.progress?.position ?? 0) == 0 ? .done : .wentOnElsewhere
    }

    private enum ResetResult { case done, wentOnElsewhere }

    /// The places of a book that came from here, before they are forgotten.
    private func ourPlaces(in audiobookId: Int, account: String, known: Int?) -> [Int] {
        var places = claim(on: audiobookId, here: savedPlace(of: audiobookId)?.position).ours + [known].compactMap { $0 }
        places += progressStore.pendingReset(account: account, audiobookId: audiobookId)?.ours ?? []
        places += [progressStore.pendingFinishPlace(account: account, audiobookId: audiobookId)].compactMap { $0 }
        return places
    }

    /// Tell the server about a finish it has not heard of, unless the book was
    /// listened to on another device since. It waits on when this fails.
    private func sendPendingFinish(of audiobookId: Int, account: String, api: SapphoAPI) async throws {
        guard let finishedAt = progressStore.pendingFinish(account: account, audiobookId: audiobookId) else { return }
        let book = try await api.getAudiobook(id: audiobookId)
        guard progressStore.pendingFinish(account: account, audiobookId: audiobookId) == finishedAt else { return }
        if PendingFinishPolicy.shouldSend(
            known: progressStore.knownServerPlace(account: account, audiobookId: audiobookId),
            server: book.progress,
            knownDuration: knownDuration(of: book)
        ) {
            try await api.markFinished(audiobookId: audiobookId)
            progressStore.serverHas(0, account: account, audiobookId: audiobookId)
        }
        // Keeps what was heard since, and a finish from a moment ago.
        guard progressStore.pendingFinish(account: account, audiobookId: audiobookId) == finishedAt else { return }
        let heardSince = progressStore.pending(account: account)[audiobookId] ?? 0
        progressStore.removePending(account: account, audiobookId: audiobookId)
        if heardSince > 0 {
            progressStore.savePending(account: account, audiobookId: audiobookId, position: heardSince)
        }
    }

    // MARK: - Starting over

    /// A change to a book that somebody asked for, sent when the requests
    /// before it are done. Somebody else may be signed in by then: it is sent
    /// for the one who asked or not at all, and throws if they are gone.
    private func change<T: Sendable>(_ work: @escaping @MainActor (SapphoAPI, String) async throws -> T) async throws -> T {
        guard let api, let account = api.accountKey else { throw APIError.notAuthenticated }
        let result = try await inOrder {
            try await api.asOneJob(account: account) { try await work(api, account) }
        }.value
        guard api.isSignedIn, api.accountKey == account else { throw APIError.notAuthenticated }
        return result
    }

    /// Without a connection it waits for the server. `shown` is the progress
    /// that the listener saw when they asked.
    func clearProgress(audiobookId: Int, shown: Progress? = nil) async throws {
        let listener = api?.accountKey
        let askedAt = Date()
        // Playing on would bring it back.
        if currentAudiobook?.id == audiobookId { pause() }
        do {
            try await change { api, account in
                try await api.clearProgress(audiobookId: audiobookId)
                self.forgetPlace(audiobookId: audiobookId, account: account)
            }
            await startOver(audiobookId: audiobookId)
        } catch APIError.networkError {
            guard let listener, api?.accountKey == listener else { throw APIError.notAuthenticated }
            // Starting over also forgets what waits, and the server's place.
            let known = progressStore.newestServerPlace(account: listener, audiobookId: audiobookId, showed: shown)
            let ours = ourPlaces(in: audiobookId, account: listener, known: known)
            forgetPlace(audiobookId: audiobookId, account: listener)
            await startOver(audiobookId: audiobookId)
            progressStore.setServerPlace(known, account: listener, audiobookId: audiobookId)
            progressStore.savePendingReset(
                PendingReset(kind: .clear, askedAt: askedAt, ours: ours), account: listener, audiobookId: audiobookId
            )
        }
        DownloadManager.shared.updatePosition(audiobookId: audiobookId, position: 0, completed: 0)
    }

    /// "Mark Finished" in the menu. Somebody listening to it right now goes on.
    /// Without a connection it waits for the server, like a book heard to its end.
    func markFinished(audiobookId: Int, shown: Progress? = nil) async throws {
        let listener = api?.accountKey
        let askedAt = Date()
        var waits = false
        do {
            try await change { api, account in
                try await api.markFinished(audiobookId: audiobookId)
                if self.currentAudiobook?.id == audiobookId, self.isPlaying {
                    self.progressStore.serverHas(0, account: account, audiobookId: audiobookId)
                } else {
                    self.forgetPlace(audiobookId: audiobookId, account: account)
                }
            }
        } catch APIError.networkError {
            guard listener != nil, api?.accountKey == listener else { throw APIError.notAuthenticated }
            waits = true
        }
        let goesOn = currentAudiobook?.id == audiobookId && isPlaying
        if waits, let listener {
            // Starting over also forgets what waits, and the server's place.
            let known = progressStore.newestServerPlace(account: listener, audiobookId: audiobookId, showed: shown)
            let place = savedPlace(of: audiobookId)?.position ?? known
            if !goesOn {
                forgetPlace(audiobookId: audiobookId, account: listener)
                await startOver(audiobookId: audiobookId)
            }
            progressStore.setServerPlace(known, account: listener, audiobookId: audiobookId)
            progressStore.savePendingFinish(account: listener, audiobookId: audiobookId, place: place, at: askedAt)
        } else if !goesOn {
            await startOver(audiobookId: audiobookId)
        }
        if !goesOn { DownloadManager.shared.updatePosition(audiobookId: audiobookId, position: 0, completed: 1) }
    }

    /// This device's place in a book is its beginning, from now on.
    private func forgetPlace(audiobookId: Int, account: String) {
        _ = newPlace(of: audiobookId)
        progressStore.removePending(account: account, audiobookId: audiobookId)
        progressStore.serverHas(0, account: account, audiobookId: audiobookId)
        progressStore.saveLocal(account: account, audiobookId: audiobookId, position: 0)
    }

    private func startOver(audiobookId: Int) async {
        guard currentAudiobook?.id == audiobookId else { return }
        cancelStart()
        player?.pause()
        isPlaying = false
        pausedAt = Date()
        await takeOver(0, server: nil)
    }

    // MARK: - Not finished after all

    /// Takes the "finished" off a book. The server answers with the place the
    /// book was at when it was marked; everything this device remembers has to
    /// agree, or the end of the book would be sent back and finish it again.
    /// Without a connection it waits for the server, which may then know a
    /// better place than this device does.
    func markNotFinished(audiobookId: Int, shown: Progress? = nil) async throws -> Progress {
        let listener = api?.accountKey
        let askedAt = Date()
        do {
            let place: Progress = try await change { api, account in
                let place = try await api.markNotFinished(audiobookId: audiobookId)
                _ = self.newPlace(of: audiobookId)
                self.progressStore.removePending(account: account, audiobookId: audiobookId)
                self.progressStore.serverHas(place.position, account: account, audiobookId: audiobookId)
                self.progressStore.saveLocal(account: account, audiobookId: audiobookId, position: place.position)
                return place
            }
            await goBack(to: place, audiobookId: audiobookId)
            return place
        } catch APIError.networkError {
            guard let listener, api?.accountKey == listener else { throw APIError.notAuthenticated }
            let goesOn = currentAudiobook?.id == audiobookId && isPlaying
            let known = progressStore.newestServerPlace(account: listener, audiobookId: audiobookId, showed: shown)
            let ours = ourPlaces(in: audiobookId, account: listener, known: known)
            let place = Progress(position: placeBeforeFinish(of: audiobookId, account: listener), completed: 0)
            var heardSince = progressStore.pending(account: listener)[audiobookId] ?? 0
            if !goesOn {
                _ = newPlace(of: audiobookId)
                progressStore.saveLocal(account: listener, audiobookId: audiobookId, position: place.position)
                // Not sent before the book was finished: the server still has to hear of it.
                let isKnown = known.map { PlacePolicy.isSame($0, place.position) } ?? false
                heardSince = isKnown ? 0 : place.position
            }
            await goBack(to: place, audiobookId: audiobookId)
            // Going back also forgets what waits, and the server's place.
            progressStore.setServerPlace(known, account: listener, audiobookId: audiobookId)
            progressStore.savePendingReset(
                PendingReset(kind: .notFinished, askedAt: askedAt, ours: ours), account: listener, audiobookId: audiobookId, position: heardSince
            )
            return place
        }
    }

    /// Where a book was when it was marked finished, if that was here and the
    /// server has not heard of it. Otherwise only the server knows: 0. Going
    /// back to the very end would finish the book again.
    private func placeBeforeFinish(of audiobookId: Int, account: String) -> Int {
        guard let place = progressStore.pendingFinishPlace(account: account, audiobookId: audiobookId) else { return 0 }
        let book = currentAudiobook?.id == audiobookId ? currentAudiobook
            : DownloadManager.shared.cachedMeta[audiobookId]?.toAudiobook()
        let isEnd = PlaybackCompletionPolicy.isGenuineEnd(
            position: TimeInterval(place), knownDuration: book.flatMap { knownDuration(of: $0) }
        )
        return isEnd ? 0 : place
    }

    private func goBack(to place: Progress, audiobookId: Int) async {
        let isLoaded = currentAudiobook?.id == audiobookId
        // Somebody listening to it right now stays where they are.
        let position = isLoaded && isPlaying ? Int(self.position) : place.position
        if isLoaded, isPlaying { savePlaybackState() }
        DownloadManager.shared.updatePosition(audiobookId: audiobookId, position: position, completed: 0)
        if isLoaded, !isPlaying {
            await takeOver(position, server: place)
        }
    }

    // MARK: - Logout

    /// Everything playback-related that must happen before the session is
    /// cleared: send the final position while the token still works, stop
    /// without queuing another sync, and forget this account's queued and
    /// saved progress so nothing replays into the next account.
    func prepareForLogout() async {
        let wasListening = isPlaying
        cancelStart()
        player?.pause()
        isPlaying = false
        try? await Deadline.run(seconds: 5) { await self.sendEverything(wasListening: wasListening) }
        let account = api?.accountKey
        stop(syncProgress: false)
        // What is still on its way is not queued again.
        newestPlace = [:]
        if let account {
            progressStore.clear(account: account)
            HomeFeedStore.shared.clear(account: account)
        }
        hlsUnsupportedBookIds = []
    }

    // MARK: - Now Playing Info

    private func updateNowPlayingInfo() {
        guard let audiobook = currentAudiobook else { return }

        let showChapterProgress = ChapterProgressSetting.isOn()
        let chapters = audiobook.chapters ?? []
        let chapterIndex = currentChapter.flatMap { chapter in chapters.firstIndex { $0.id == chapter.id } }

        // While waiting for audio the clock must not run on; the second line
        // (under the book title in CarPlay) says why nothing is heard yet.
        let waiting = isPlaying && isBuffering
        let text = NowPlayingText.lines(
            bookTitle: audiobook.title,
            author: audiobook.author,
            series: audiobook.series,
            chapterTitle: currentChapter?.title,
            chapterNumber: chapterIndex.map { $0 + 1 },
            chapterCount: chapters.isEmpty ? nil : chapters.count,
            waiting: waiting
        )

        var info = [String: Any]()
        info[MPMediaItemPropertyTitle] = text.title
        info[MPMediaItemPropertyArtist] = text.artist
        info[MPMediaItemPropertyAlbumTitle] = text.album
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying && !waiting ? playbackSpeed : 0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = playbackSpeed
        if let chapterIndex {
            info[MPNowPlayingInfoPropertyChapterCount] = chapters.count
            info[MPNowPlayingInfoPropertyChapterNumber] = chapterIndex + 1
        }

        if showChapterProgress, let chapter = currentChapter {
            // Chapter-scoped progress: the scrubber covers the current chapter
            let chapterStart = chapter.startTime
            info[MPMediaItemPropertyPlaybackDuration] = PositionMath.barLength(chapter: chapter, bookLength: duration)
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(0, position - chapterStart)
        } else {
            // Full book progress
            info[MPMediaItemPropertyPlaybackDuration] = PositionMath.barLength(chapter: nil, bookLength: duration)
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        }

        if let coverURL = api?.coverURL(for: audiobook.id) {
            let cacheKey = coverURL.absoluteString

            // Check cache synchronously — set artwork immediately if available
            if let cached = ImageCache.shared.image(for: cacheKey) {
                let artwork = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
                info[MPMediaItemPropertyArtwork] = artwork
            } else if let artURL = api?.coverURL(for: audiobook.id, width: CoverURL.artworkWidth) {
                // Cache miss: fetch a server-resized copy (an original can be
                // megabytes, competing with the audio on a slow link), once --
                // this runs every few seconds while playing.
                let artKey = artURL.absoluteString
                if let cached = ImageCache.shared.image(for: artKey) {
                    info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
                } else if artworkFetchKey != artKey {
                    artworkFetchKey = artKey
                    var coverRequest = URLRequest(url: artURL, timeoutInterval: 30)
                    for (field, value) in (api?.authHeaders ?? [:]) {
                        coverRequest.setValue(value, forHTTPHeaderField: field)
                    }
                    let bookId = audiobook.id
                    Task {
                        defer { if self.artworkFetchKey == artKey { self.artworkFetchKey = nil } }
                        do {
                            let (data, response) = try await URLSession.shared.data(for: coverRequest)
                            guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
                                  let image = UIImage(data: data) else { return }
                            ImageCache.shared.setImage(image, for: artKey)
                            guard self.currentAudiobook?.id == bookId else { return }
                            let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                            var updatedInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                            updatedInfo[MPMediaItemPropertyArtwork] = artwork
                            MPNowPlayingInfoCenter.default().nowPlayingInfo = updatedInfo
                        } catch {
                            print("Failed to load cover art: \(error)")
                        }
                    }
                }
            }
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - Remote Commands

    private func setupRemoteCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()

        // Remote command handlers are nonisolated entry points — hop onto the
        // main actor before touching player state.
        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.resume()
            }
            return .success
        }

        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.pause()
            }
            return .success
        }

        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                self?.togglePlayPause()
            }
            return .success
        }

        updateSkipIntervals()
        commandCenter.skipForwardCommand.addTarget { [weak self] _ in
            let seconds = UserDefaults.standard.integer(forKey: "skipForwardSeconds")
            Task { @MainActor in
                self?.skipForward(seconds: TimeInterval(seconds > 0 ? seconds : 30))
            }
            return .success
        }

        commandCenter.skipBackwardCommand.addTarget { [weak self] _ in
            let seconds = UserDefaults.standard.integer(forKey: "skipBackwardSeconds")
            Task { @MainActor in
                self?.skipBackward(seconds: TimeInterval(seconds > 0 ? seconds : 15))
            }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let positionTime = event.positionTime
            Task { @MainActor in
                guard let self = self else { return }
                // With chapter progress on, the scrubber position is
                // chapter-relative; convert to global.
                let chapter = ChapterProgressSetting.isOn() ? self.currentChapter : nil
                guard let target = PositionMath.seekTarget(
                    elapsed: positionTime,
                    start: chapter?.startTime ?? 0,
                    length: PositionMath.barLength(chapter: chapter, bookLength: self.duration)
                ) else { return }
                await self.seek(to: target)
            }
            return .success
        }
    }

    /// The skip lengths on the lock screen and in the car.
    func updateSkipIntervals() {
        let commandCenter = MPRemoteCommandCenter.shared()
        let skipForward = UserDefaults.standard.integer(forKey: "skipForwardSeconds")
        let skipBackward = UserDefaults.standard.integer(forKey: "skipBackwardSeconds")
        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: skipForward > 0 ? skipForward : 30)]
        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: skipBackward > 0 ? skipBackward : 15)]
    }

    // MARK: - Interruption Handling

    private var wasPlayingBeforeInterruption = false

    private func setupInterruptionHandling() {
        // All observers are delivered on the explicit .main queue, so it's safe
        // to assume main-actor isolation inside the handlers.
        notificationTokens.add(NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                self?.handleInterruption(notification: notification)
            }
        })
        notificationTokens.add(NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                self?.handleRouteChange(notification: notification)
            }
        })
        notificationTokens.add(NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let endedItem = notification.object as AnyObject?
            MainActor.assumeIsolated {
                // Only our own current item; other AVPlayerItems (previews,
                // a replaced item finishing late) must not finish the book.
                guard let self, endedItem === self.playerItem else { return }
                self.handlePlaybackEnd()
            }
        })
    }

    private func handleInterruption(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }

        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            player?.pause()
            playbackStopped()
        case .ended:
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            let wasPlaying = wasPlayingBeforeInterruption
            wasPlayingBeforeInterruption = false
            if InterruptionPolicy.shouldResume(
                systemSaysShouldResume: options.contains(.shouldResume),
                wasPlaying: wasPlaying
            ) {
                start(rewinding: false)
            }
        @unknown default:
            break
        }
    }

    private func handleRouteChange(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else {
            return
        }

        switch reason {
        case .oldDeviceUnavailable:
            // Device disconnected (CarPlay off, headphones unplugged, AirPlay off).
            // Pause, and stay paused until the user says otherwise, also when
            // a call that is going on ends.
            if InterruptionPolicy.staysPaused(afterDisconnect: AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)) {
                wasPlayingBeforeInterruption = false
            }
            player?.pause()
            playbackStopped()
        case .newDeviceAvailable:
            // New device connected (CarPlay, Bluetooth, etc.)
            // Don't auto-resume, let the user press play
            if isPlaying { takeAudio() }
            updateNowPlayingInfo()
        case .override, .routeConfigurationChange:
            // Never resume here. This used to restart playback when headphones
            // had been unplugged earlier, so an unrelated reconfiguration
            // (another app's category change, the AirPlay picker, CarPlay
            // negotiation) played the book out of the phone speaker. Playing
            // audio continues by itself; paused audio waits for the user.
            break
        default:
            break
        }
    }

    /// The audio ran out. Internal for tests.
    func handlePlaybackEnd() {
        guard let audiobook = currentAudiobook, let api = api else { return }
        isPlaying = false
        pausedAt = Date()
        updateNowPlayingInfo()

        let known = PlaybackCompletionPolicy.knownDuration(
            bookDuration: audiobook.duration,
            chapters: audiobook.chapters
        )
        guard PlaybackCompletionPolicy.isGenuineEnd(position: position, knownDuration: known) else {
            // The audio stopped well before the book's known end: part 1 of an
            // unmerged multi-file book, or a truncated file. Marking it
            // finished would reset it to 0 and queue the next in the series.
            // Keep the real position instead and say what happened.
            recordPlace()
            if isPlayingLocalFile {
                DownloadManager.shared.invalidateDownload(
                    audiobookId: audiobook.id,
                    reason: "The downloaded file ended early. Download it again."
                )
                playbackError = "The downloaded file ended early, so it was removed. Play again to stream, or download it again."
            } else {
                playbackError = "Playback stopped before the end of the book. The server may not have the whole book in one file."
            }
            return
        }

        // The next play starts over, also when the server can't be told now.
        let account = api.accountKey
        let store = progressStore
        _ = newPlace(of: audiobook.id)
        if let account { store.savePendingFinish(account: account, audiobookId: audiobook.id) }
        lastSyncPosition = 0
        position = 0
        destination = nil
        placeChanges += 1
        placeQuestion = nil
        savePlaybackState()
        DownloadManager.shared.updatePosition(audiobookId: audiobook.id, position: 0, completed: 1)
        let load = loads
        Task {
            guard load == loads else { return }
            await move(to: 0)
        }

        // After a position that is still on its way, which would put the place
        // back at the end. For the one who listened, whoever is signed in then.
        guard let account else { return }
        inOrder {
            do {
                try await self.briefly(api, account: account) {
                    try await api.markFinished(audiobookId: audiobook.id)
                }
                store.removePending(account: account, audiobookId: audiobook.id)
                store.serverHas(0, account: account, audiobookId: audiobook.id)
                print("Marked audiobook \(audiobook.id) as finished")
            } catch {
                print("Failed to mark audiobook as finished (queued for retry): \(error)")
            }
        }
    }

    /// Call when the app returns to foreground to ensure audio session is still valid
    func handleAppDidBecomeActive() {
        // Flush any progress that failed to sync while offline
        syncPendingProgress()

        if isPlaying { takeAudio() }
    }

    // No deinit: notification observers are removed by NotificationTokenBag's own
    // deinit, so this @MainActor class never needs to touch isolated state there.
}

