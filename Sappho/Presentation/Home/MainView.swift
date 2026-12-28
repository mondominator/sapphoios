import SwiftUI

// MARK: - Tab Enum
enum Tab {
    case home
    case library
    case search
}

struct MainView: View {
    @Environment(AudioPlayerService.self) private var audioPlayer
    @Environment(AuthRepository.self) private var authRepository
    @Environment(PhoneNotifications.self) private var phoneNotifications
    @Environment(\.sapphoAPI) private var api

    @State private var selectedTab: Tab = .home
    // showFullPlayer is on audioPlayer (shared so detail screen can trigger it)
    @Environment(\.scenePhase) private var scenePhase

    @State private var showLogoutConfirmation = false
    @State private var showProfile = false
    @State private var showDownloads = false
    @State private var showAdmin = false
    @State private var showNotificationPanel = false
    @State private var serverVersion: String?
    @State private var avatarLoader = ImageLoader()
    @State private var homeNavigationPath = NavigationPath()
    @State private var libraryNavigationPath = NavigationPath()
    @State private var unreadCount: Int = 0
    @State private var wrapModel = WrapViewModel.shared
    @AccessibilityFocusState private var isMiniPlayerFocused: Bool

    private var downloadManager: DownloadManager { DownloadManager.shared }

    private var downloadCount: Int {
        downloadManager.downloads.values.filter {
            if case .downloaded = $0 { return true }
            return false
        }.count
    }

    private var userInitial: String {
        let name = authRepository.currentUser?.username
            ?? authRepository.currentLoginUser?.username
            ?? "?"
        return String(name.prefix(1)).uppercased()
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Navigation Bar
            topBar

            // Content
            Group {
                if showProfile {
                    ProfileView()
                } else {
                    switch selectedTab {
                    case .home:
                        HomeView(navigationPath: $homeNavigationPath)
                    case .library:
                        LibraryView(navigationPath: $libraryNavigationPath)
                    case .search:
                        SearchView()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.sapphoBackground)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if audioPlayer.currentAudiobook != nil && !audioPlayer.showFullPlayer {
                MiniPlayerView(showFullPlayer: Binding(
                    get: { audioPlayer.showFullPlayer },
                    set: { newValue in
                        withAnimation(Motion.animation(.spring(response: 0.35, dampingFraction: 0.86))) {
                            audioPlayer.showFullPlayer = newValue
                        }
                    }
                ), isFocused: $isMiniPlayerFocused)
                // Larger than this it would cover most of the screen; the
                // full player has the same texts without a limit.
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        }
        // The full player lies over all this without being a sheet, so
        // VoiceOver has to be kept out of what is behind it.
        .accessibilityHidden(audioPlayer.showFullPlayer)
        .overlay {
            if audioPlayer.currentAudiobook != nil {
                GeometryReader { geometry in
                    PlayerView(showFullPlayer: Binding(
                        get: { audioPlayer.showFullPlayer },
                        set: { newValue in
                            withAnimation(Motion.animation(.spring(response: 0.35, dampingFraction: 0.86))) {
                                audioPlayer.showFullPlayer = newValue
                            }
                            // Closed by hand. When a notification closes it,
                            // the focus belongs to what that opens.
                            if !newValue { focusMiniPlayer() }
                        }
                    ))
                    // Parked below the screen while it is closed.
                    .accessibilityHidden(!audioPlayer.showFullPlayer)
                    .offset(y: audioPlayer.showFullPlayer ? 0 : geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom)
                }
                .zIndex(1)
            }
        }
        .accessibilityAction(.magicTap) {
            if audioPlayer.currentAudiobook != nil { audioPlayer.togglePlayPause() }
        }
        .announces(audioPlayer.playbackError)
        .sheet(isPresented: $showDownloads) {
            NavigationStack {
                DownloadsView()
            }
        }
        .sheet(isPresented: $showAdmin) {
            NavigationStack {
                AdminView()
            }
        }
        .alert("Logout", isPresented: $showLogoutConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Logout", role: .destructive) {
                audioPlayer.showFullPlayer = false
                Task {
                    // Final sync goes out while the token is still valid,
                    // and this account's queue is dropped before the next
                    // login can replay it.
                    await audioPlayer.prepareForLogout()
                    authRepository.clear()
                }
            }
        } message: {
            Text("Are you sure you want to logout?")
        }
        .sheet(isPresented: $showNotificationPanel) {
            NotificationPanel(
                onMarkedRead: { Task { await refreshUnreadCount() } },
                onOpen: open
            )
        }
        .onChange(of: phoneNotifications.tap, initial: true) { _, tap in
            if let tap { open(tap) }
        }
        .fullScreenCover(isPresented: $wrapModel.isStoryPresented) {
            if let wrap = wrapModel.wrap {
                WrapStoryView(wrap: wrap) { wrapModel.isStoryPresented = false }
            }
        }
        .task {
            if let api { await wrapModel.load(api: api) }
        }
        .task {
            await loadServerVersion()
            avatarLoader.load(url: api?.avatarURL(), headers: api?.authHeaders ?? [:])
        }
        .task {
            // Poll unread notification count every 2 minutes
            while !Task.isCancelled {
                await refreshUnreadCount()
                try? await Task.sleep(for: .seconds(120))
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await refreshUnreadCount() }
                // The window opens on 1 Dec: pick it up without a relaunch.
                if let api { Task { await wrapModel.load(api: api) } }
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 16) {
            // Logo - tappable to go Home
            Button {
                showProfile = false
                if selectedTab == .home {
                    homeNavigationPath = NavigationPath()
                } else {
                    selectedTab = .home
                }
            } label: {
                Image("SapphoLogo")
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .accessibilityLabel("Sappho home")

            Spacer()

            // Navigation Icons
            HStack(spacing: 4) {
                tabButton(tab: .home, icon: "house.fill")
                tabButton(tab: .library, icon: "books.vertical.fill")
                tabButton(tab: .search, icon: "magnifyingglass")
            }

            Spacer()

            // Notification bell
            notificationBell

            // Avatar with dropdown menu
            avatarMenu
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.sapphoSurface)
    }

    private func tabButton(tab: Tab, icon: String) -> some View {
        let tabLabel: String = switch tab {
        case .home: "Home"
        case .library: "Library"
        case .search: "Search"
        }
        return Button {
            showProfile = false
            if selectedTab == tab {
                switch tab {
                case .home: homeNavigationPath = NavigationPath()
                case .library: libraryNavigationPath = NavigationPath()
                case .search: break
                }
            } else {
                selectedTab = tab
            }
        } label: {
            Image(systemName: icon)
                .font(.sapphoIconSmall)
                .foregroundColor(.sapphoTextMuted)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(tabLabel)
        .accessibilityAddTraits(selectedTab == tab && !showProfile ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            Label(tabLabel, systemImage: icon)
        }
    }

    // MARK: - Avatar Menu

    private var avatarMenu: some View {
        Menu {
            // Profile
            Button {
                showProfile = true
            } label: {
                Label("Profile", systemImage: "person.fill")
            }

            // Downloads
            Button {
                showDownloads = true
            } label: {
                Label(
                    downloadCount > 0 ? "Downloads (\(downloadCount))" : "Downloads",
                    systemImage: "arrow.down.circle"
                )
            }

            // Admin (if admin)
            if authRepository.isAdmin {
                Button {
                    showAdmin = true
                } label: {
                    Label("Admin", systemImage: "gearshape.fill")
                }
            }

            Divider()

            // Logout
            Button(role: .destructive) {
                showLogoutConfirmation = true
            } label: {
                Label("Logout", systemImage: "rectangle.portrait.and.arrow.right")
            }

            Divider()

            // Version info (non-interactive labels)
            Text("App v\(appVersion)")
            if let serverVersion {
                Text("Server v\(serverVersion)")
            }
        } label: {
            if let image = avatarLoader.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
            } else {
                avatarInitialView
            }
        }
        .accessibilityLabel("User menu")
        .accessibilityHint("Profile, downloads and logout")
        .accessibilityShowsLargeContentViewer {
            Label("User menu", systemImage: "person.fill")
        }
    }

    private var avatarInitialView: some View {
        ZStack {
            Circle()
                .fill(Color.sapphoPrimaryFill)
                .frame(width: 40, height: 40)
            Text(userInitial)
                .font(.sapphoSubheadline)
                .foregroundColor(.white)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }

    // MARK: - Notification Bell

    private var notificationBell: some View {
        Button {
            showNotificationPanel = true
        } label: {
            Image(systemName: "bell")
                .font(.sapphoIconSmall)
                .foregroundColor(.sapphoTextMuted)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    if unreadCount > 0 {
                        Text("\(unreadCount)")
                            .font(.sapphoTinyBold)
                            .foregroundColor(.white)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Color.red)
                            .clipShape(Circle())
                            .offset(x: 4, y: -2)
                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    }
                }
                .growTapArea(2, 2)
        }
        .trimTapArea(2, 2)
        .accessibilityLabel("Notifications")
        .accessibilityValue(unreadCount > 0 ? "\(unreadCount) unread" : "None unread")
        .accessibilityShowsLargeContentViewer {
            Label("Notifications", systemImage: "bell")
        }
    }

    // MARK: - Helpers

    private func open(_ target: NotificationTarget) {
        showProfile = false
        selectedTab = .library
        libraryNavigationPath = LibraryNavigationView.path(to: target)
    }

    /// A tap on a notification of the phone, also when that started the app.
    private func open(_ tap: NotificationTap) {
        phoneNotifications.tapHandled()
        audioPlayer.showFullPlayer = false
        showDownloads = false
        showAdmin = false
        wrapModel.isStoryPresented = false
        showNotificationPanel = tap.target == nil
        if let target = tap.target { open(target) }
        if let id = tap.itemId {
            Task {
                try? await api?.markNotificationRead(id: id)
                await refreshUnreadCount()
            }
        }
    }

    private func focusMiniPlayer() {
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            if !audioPlayer.showFullPlayer { isMiniPlayerFocused = true }
        }
    }

    private func refreshUnreadCount() async {
        if let count = try? await api?.getUnreadNotificationCount() {
            await MainActor.run {
                unreadCount = count.count
                if count.count == 0 { phoneNotifications.allRead() }
            }
        }
    }

    private func loadServerVersion() async {
        do {
            let health = try await api?.getHealth()
            serverVersion = health?.version
        } catch {
            // Silently fail - version info is non-critical
        }
    }
}

// MARK: - Mini Player
struct MiniPlayerView: View {
    @Environment(AudioPlayerService.self) private var audioPlayer
    @AppStorage("showChapterProgress") private var showChapterProgress = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var showFullPlayer: Bool
    let isFocused: AccessibilityFocusState<Bool>.Binding
    @Environment(\.dynamicTypeSize) private var typeSize
    private var isAccessibilitySize: Bool { typeSize.isAccessibilitySize }

    @State private var isSeeking = false
    @State private var seekPosition: Double = 0
    @State private var coverPulsing = false
    @State private var gradientPhase: CGFloat = 0
    @State private var playButtonGlowing = false

    private var progressPercent: Double {
        if isSeeking { return seekPosition }
        if showChapterProgress, let chapter = audioPlayer.currentChapter {
            let chapterDuration = chapter.duration ?? (audioPlayer.duration - chapter.startTime)
            guard chapterDuration > 0 else { return 0 }
            return max(0, min(1, (audioPlayer.position - chapter.startTime) / chapterDuration))
        }
        guard audioPlayer.duration > 0 else { return 0 }
        return audioPlayer.position / audioPlayer.duration
    }

    private var playButtonColor: Color {
        audioPlayer.isPlaying
            ? Color.sapphoPauseFill
            : Color.sapphoPlayFill
    }

    /// The chapter or the whole book, as the bar shows it.
    private var barStart: TimeInterval {
        showChapterProgress ? audioPlayer.currentChapter?.startTime ?? 0 : 0
    }

    private var barDuration: TimeInterval {
        guard showChapterProgress, let chapter = audioPlayer.currentChapter else { return audioPlayer.duration }
        return chapter.duration ?? (audioPlayer.duration - chapter.startTime)
    }

    private func startPulsing() {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 2.5).repeatForever(autoreverses: true)) {
            coverPulsing = true
        }
        withAnimation(.linear(duration: 2.0).repeatForever(autoreverses: false)) {
            gradientPhase = 1.5
        }
    }

    private func stopPulsing() {
        withAnimation(.easeInOut(duration: 0.3)) {
            coverPulsing = false
            gradientPhase = 0
        }
    }

    private func openFullPlayer() {
        withAnimation(Motion.animation(.spring(response: 0.35, dampingFraction: 0.86))) {
            audioPlayer.showFullPlayer = true
        }
    }

    var body: some View {
        if let audiobook = audioPlayer.currentAudiobook {
            VStack(spacing: 0) {
                PlaybackErrorBanner()
                    .padding(.horizontal, 8)
                    .padding(.bottom, audioPlayer.playbackError == nil ? 0 : 6)

                // Animated gradient progress bar
                GeometryReader { geometry in
                    let progressWidth = geometry.size.width * max(0, min(1, progressPercent))
                    ZStack(alignment: .leading) {
                        // Track
                        Rectangle()
                            .fill(Color.sapphoTrack)
                            .frame(height: 3)
                            .frame(maxHeight: .infinity, alignment: .center)
                        // Animated gradient fill
                        Rectangle()
                            .fill(
                                audioPlayer.isPlaying
                                    ? LinearGradient(
                                        colors: [
                                            Color.sapphoPrimaryLight,
                                            Color.sapphoPlayingGreen,
                                            Color.sapphoPrimaryLight
                                        ],
                                        startPoint: UnitPoint(x: gradientPhase - 0.5, y: 0.5),
                                        endPoint: UnitPoint(x: gradientPhase + 0.5, y: 0.5)
                                    )
                                    : LinearGradient(
                                        colors: [Color.sapphoPrimaryLight],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                            )
                            .frame(width: progressWidth, height: 3)
                            .frame(maxHeight: .infinity, alignment: .center)
                        // Glowing thumb
                        if progressPercent > 0 {
                            Circle()
                                .fill(audioPlayer.isPlaying ? Color.sapphoPlayingGreen : Color.sapphoPrimaryLight)
                                .frame(width: 12, height: 12)
                                .shadow(color: (audioPlayer.isPlaying ? Color.sapphoPlayingGreen : Color.sapphoPrimaryLight).opacity(0.6), radius: audioPlayer.isPlaying ? 6 : 2)
                                .offset(x: progressWidth - 6)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                isSeeking = true
                                let percent = max(0, min(1, value.location.x / geometry.size.width))
                                seekPosition = percent
                            }
                            .onEnded { value in
                                let percent = max(0, min(1, value.location.x / geometry.size.width))
                                let targetTime: Double
                                if showChapterProgress, let chapter = audioPlayer.currentChapter {
                                    let chapterDuration = chapter.duration ?? (audioPlayer.duration - chapter.startTime)
                                    targetTime = chapter.startTime + percent * chapterDuration
                                } else {
                                    targetTime = percent * audioPlayer.duration
                                }
                                Task {
                                    await audioPlayer.seek(to: targetTime)
                                }
                                isSeeking = false
                            }
                    )
                }
                .frame(height: 20)
                .padding(.horizontal, 8)
                .playbackPositionAccessibility(
                    label: showChapterProgress && audioPlayer.currentChapter != nil ? "Chapter position" : "Playback position",
                    position: (audioPlayer.steppedPosition ?? audioPlayer.position) - barStart,
                    duration: barDuration
                ) { forward in
                    audioPlayer.stepPosition(forward: forward, start: barStart, length: barDuration)
                }

                // Main content
                AdaptiveStack(spacing: 10) {
                    HStack(spacing: 10) {
                        // Cover art
                        CoverImage(audiobookId: audiobook.id, cornerRadius: 8)
                            .frame(width: 56, height: 56)
                            .shadow(color: (audioPlayer.isPlaying ? Color.sapphoPlayingGreen : Color.sapphoPrimaryLight).opacity(0.4), radius: 8)
                            .scaleEffect(audioPlayer.isPlaying && coverPulsing ? 1.04 : 1.0)

                        // Title + Author + Chapter
                        VStack(alignment: .leading, spacing: 2) {
                            // Marquee title when playing, static when paused
                            if audioPlayer.isPlaying {
                                MarqueeText(text: audiobook.title, font: .sapphoCaptionSemibold)
                                    .foregroundColor(.white)
                            } else {
                                Text(audiobook.title)
                                    .font(.sapphoCaptionSemibold)
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                            }

                            Text(audiobook.author ?? "Unknown Author")
                                .font(.sapphoSmall)
                                .foregroundColor(.sapphoTextMuted)
                                .lineLimit(1)

                            // Chapter name (if available)
                            if let chapter = audioPlayer.currentChapter, let chapterTitle = chapter.ownTitle {
                                Text(chapterTitle)
                                    .font(.sapphoTiny)
                                    .foregroundColor(Color.sapphoPrimaryLight.opacity(0.8))
                                    .lineLimit(1)
                            } else {
                                MiniPlayerTimeDisplay(
                                    position: audioPlayer.position,
                                    duration: audioPlayer.duration,
                                    isPlaying: audioPlayer.isPlaying,
                                    showChapterProgress: showChapterProgress,
                                    currentChapter: audioPlayer.currentChapter
                                )
                            }
                        }
                        // Fill the gap up to the buttons. A paused title is plain
                        // Text sized to its words; only the playing marquee
                        // stretched, so the gap was dead while paused.
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 4)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(SpokenText.nowPlaying(title: audiobook.title, author: audiobook.author))
                    .accessibilityValue(SpokenText.playbackState(
                        isPlaying: audioPlayer.isPlaying,
                        isBuffering: audioPlayer.isBuffering,
                        chapter: audioPlayer.currentChapterTitle
                    ))
                    .accessibilityHint("Opens the player")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { openFullPlayer() }
                    .accessibilityFocused(isFocused)

                    HStack(spacing: 10) {
                        // Skip backward
                        Button {
                            audioPlayer.skipBackward(seconds: 10)
                        } label: {
                            Image(systemName: "gobackward.10")
                                .font(.sapphoIconTiny)
                                .foregroundColor(.sapphoTextMuted)
                                .frame(width: 36, height: 44)
                                .contentShape(Rectangle())
                        }
                        .frame(width: 36, height: 36)
                        .accessibilityLabel("Skip back 10 seconds")

                        // Play/Pause
                        Button {
                            audioPlayer.togglePlayPause()
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(playButtonColor)
                                    .frame(width: 52, height: 52)
                                    .scaleEffect(audioPlayer.isPlaying ? (playButtonGlowing ? 1.08 : 1.0) : 1.0)
                                    .shadow(color: playButtonColor.opacity(audioPlayer.isPlaying ? (playButtonGlowing ? 0.6 : 0.2) : 0), radius: audioPlayer.isPlaying ? 12 : 0)
                                Image(systemName: audioPlayer.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.sapphoIconMedium)
                                    .foregroundColor(.white)
                            }
                            .animation(.easeInOut(duration: 3.0).repeatForever(autoreverses: true), value: playButtonGlowing)
                        }
                        .frame(width: 52, height: 52)
                        .accessibilityLabel(audioPlayer.isPlaying ? "Pause" : "Play")
                        .accessibilityValue(audioPlayer.isPlaying ? "Playing" : "Paused")
                        .accessibilityAddTraits(audioPlayer.isPlaying ? [] : .startsMediaSession)
                        .onChange(of: audioPlayer.isPlaying) { _, isPlaying in
                            playButtonGlowing = isPlaying && !reduceMotion
                        }
                        .onAppear {
                            if audioPlayer.isPlaying && !reduceMotion {
                                playButtonGlowing = true
                            }
                        }

                        // Skip forward
                        Button {
                            audioPlayer.skipForward(seconds: 10)
                        } label: {
                            Image(systemName: "goforward.10")
                                .font(.sapphoIconTiny)
                                .foregroundColor(.sapphoTextMuted)
                                .frame(width: 36, height: 44)
                                .contentShape(Rectangle())
                        }
                        .frame(width: 36, height: 36)
                        .accessibilityLabel("Skip forward 10 seconds")
                    }
                    .frame(maxWidth: isAccessibilitySize ? .infinity : nil)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                // The whole row opens the full player, playing or paused;
                // the skip and play buttons keep their own taps.
                .contentShape(Rectangle())
                .onTapGesture { openFullPlayer() }
            }
            .background(Color.sapphoSurfaceElevated)
            .animation(.easeInOut(duration: 0.3), value: audioPlayer.isPlaying)
            .onChange(of: audioPlayer.isPlaying) { _, playing in
                if playing { startPulsing() } else { stopPulsing() }
            }
            .onAppear {
                if audioPlayer.isPlaying { startPulsing() }
            }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced { stopPulsing() } else if audioPlayer.isPlaying { startPulsing() }
                playButtonGlowing = audioPlayer.isPlaying && !reduced
            }
            .gesture(
                DragGesture(minimumDistance: 30, coordinateSpace: .local)
                    .onEnded { value in
                        // Swipe up to open full player
                        if value.translation.height < -50 { openFullPlayer() }
                    }
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Mini player")
        }
    }
}

// MARK: - Marquee Text
struct MarqueeText: View {
    let text: String
    let font: SapphoFont
    /// Follows the text size, as the text does.
    @ScaledMetric(relativeTo: .footnote) private var height: CGFloat = 18
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var offset: CGFloat = 0
    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var animationId = UUID()

    private var needsScroll: Bool { !reduceMotion && textWidth > containerWidth && containerWidth > 0 }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            Group {
                if needsScroll {
                    HStack(spacing: 40) {
                        Text(text).font(font).fixedSize()
                        Text(text).font(font).fixedSize()
                    }
                    .offset(x: offset)
                    .id(animationId)
                } else {
                    Text(text)
                        .font(font)
                        .lineLimit(1)
                }
            }
            .onAppear {
                containerWidth = w
                if needsScroll { startScrolling() }
            }
            .onChange(of: w) { _, newWidth in
                containerWidth = newWidth
                restartIfNeeded()
            }
            .onChange(of: text) { _, _ in
                // Re-measure text width
                textWidth = 0
                offset = 0
                animationId = UUID()
            }
            .onChange(of: textWidth) { _, _ in
                restartIfNeeded()
            }
            .onChange(of: reduceMotion) { _, _ in
                restartIfNeeded()
            }
        }
        .frame(height: height)
        .clipped()
        .overlay(
            Text(text).font(font).fixedSize()
                .hidden()
                .background(GeometryReader { textGeo in
                    Color.clear
                        .onAppear { textWidth = textGeo.size.width }
                        .onChange(of: text) { _, _ in
                            textWidth = textGeo.size.width
                        }
                        .onChange(of: textGeo.size.width) { _, width in
                            textWidth = width
                        }
                })
        )
    }

    private func restartIfNeeded() {
        offset = 0
        animationId = UUID()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if needsScroll { startScrolling() }
        }
    }

    private func startScrolling() {
        guard needsScroll else { return }
        let scrollDistance = textWidth + 40
        offset = 0
        withAnimation(.linear(duration: Double(scrollDistance) / 30.0).repeatForever(autoreverses: false)) {
            offset = -scrollDistance
        }
    }
}

// MARK: - Mini Player Time Display
struct MiniPlayerTimeDisplay: View {
    let position: TimeInterval
    let duration: TimeInterval
    let isPlaying: Bool
    var showChapterProgress: Bool = false
    var currentChapter: Chapter? = nil

    private var displayPosition: TimeInterval {
        if showChapterProgress, let chapter = currentChapter {
            return max(0, position - chapter.startTime)
        }
        return position
    }

    private var displayDuration: TimeInterval {
        if showChapterProgress, let chapter = currentChapter {
            return chapter.duration ?? (duration - chapter.startTime)
        }
        return duration
    }

    var body: some View {
        Text("\(formatTime(displayPosition)) / \(formatTime(displayDuration))")
            .font(.sapphoTiny)
            .foregroundColor(isPlaying
                ? Color.sapphoPrimaryLight
                : .sapphoTextMuted
            )
            .contentTransition(.numericText())
    }

}

#Preview {
    MainView()
        .environment(AuthRepository())
        .environment(AudioPlayerService())
}
