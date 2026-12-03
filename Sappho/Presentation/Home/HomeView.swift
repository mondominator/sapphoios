import SwiftUI

struct HomeView: View {
    @Environment(\.sapphoAPI) private var api
    @Environment(AudioPlayerService.self) private var audioPlayer
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AuthRepository.self) private var authRepository
    @Binding var navigationPath: NavigationPath

    /// Shared with CarPlay, and saved per account: Home opens with the last
    /// feed and each section refreshes on its own (see HomeFeedStore).
    private let feed = HomeFeedStore.shared
    @State private var isOffline = false

    private let networkMonitor = NetworkMonitor.shared
    private let wrapModel = WrapViewModel.shared

    private var continueListening: [Audiobook] { feed.books(.continueListening) }
    private var recentlyAdded: [Audiobook] { feed.books(.recentlyAdded) }
    private var listenAgain: [Audiobook] { feed.books(.listenAgain) }
    private var upNext: [Audiobook] { feed.books(.upNext) }

    /// A spinner only when there is genuinely nothing to show yet.
    private var isLoading: Bool {
        feedIsEmpty && downloadedBooks.isEmpty && !isOffline
            && HomeSectionKind.allCases.contains {
                let status = feed.state($0).status
                return status == .loading || status == .notLoaded
            }
    }

    /// The server's error, only when every section failed with one.
    private var errorMessage: String? { feed.serverErrorMessage }

    private var downloadedBooks: [Audiobook] {
        DownloadManager.shared.downloadedAudiobooks()
    }

    private var feedIsEmpty: Bool {
        continueListening.isEmpty && recentlyAdded.isEmpty
            && listenAgain.isEmpty && upNext.isEmpty
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            ScrollView {
                VStack(spacing: 0) {
                    // Offline banner
                    if isOffline {
                        HStack(spacing: 8) {
                            Image(systemName: "wifi.slash")
                                .font(.sapphoDetail)
                            Text("No internet connection")
                                .font(.sapphoCaption)
                            Spacer()
                            Button("Retry") {
                                Task { await loadData() }
                            }
                            .font(.sapphoCaption)
                            .foregroundColor(.white)
                            .accessibilityHint("Double tap to retry connection")
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.sapphoError.opacity(0.9))
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("No internet connection")
                        .accessibilityAddTraits(.isStaticText)
                    }

                    if let wrap = wrapModel.wrap, wrapModel.showsBanner(isAdmin: authRepository.isAdmin) {
                        WrapBannerView(
                            wrap: wrap,
                            onOpen: { wrapModel.openStory() },
                            onDismiss: { withAnimation { wrapModel.dismissBanner() } }
                        )
                        .padding(.top, 12)
                        .transition(.opacity)
                    }
                }

                if isLoading {
                    LoadingView(message: "Loading your library...")
                } else if let error = errorMessage, downloadedBooks.isEmpty, feedIsEmpty {
                    ErrorView(message: error) {
                        Task { await loadData() }
                    }
                } else {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        // Downloaded (show first when offline)
                        if isOffline && !downloadedBooks.isEmpty {
                            AudiobookSection(
                                title: "Downloaded",
                                audiobooks: downloadedBooks,
                                cardSize: 160,
                                titleSize: 20
                            )
                        }

                        // Continue Listening
                        if !continueListening.isEmpty {
                            AudiobookSection(
                                title: "Continue Listening",
                                audiobooks: continueListening,
                                cardSize: 160,
                                titleSize: 20
                            )
                        }

                        // Up Next
                        if !upNext.isEmpty {
                            AudiobookSection(
                                title: "Up Next",
                                audiobooks: upNext,
                                cardSize: 140,
                                titleSize: 16
                            )
                        }

                        // Recently Added
                        if !recentlyAdded.isEmpty {
                            AudiobookSection(
                                title: "Recently Added",
                                audiobooks: recentlyAdded,
                                cardSize: 140,
                                titleSize: 16
                            )
                        }

                        // Listen Again
                        if !listenAgain.isEmpty {
                            AudiobookSection(
                                title: "Listen Again",
                                audiobooks: listenAgain,
                                cardSize: 110,
                                titleSize: 14,
                                showCheckmark: false
                            )
                        }

                        // Downloaded (normal position when online)
                        if !isOffline && !downloadedBooks.isEmpty {
                            AudiobookSection(
                                title: "Downloaded",
                                audiobooks: downloadedBooks,
                                cardSize: 140,
                                titleSize: 16
                            )
                        }

                        // Empty state
                        if continueListening.isEmpty && recentlyAdded.isEmpty && listenAgain.isEmpty && upNext.isEmpty && downloadedBooks.isEmpty {
                            EmptyStateView(
                                icon: "books.vertical",
                                title: "No Audiobooks Yet",
                                message: "Add some audiobooks to your library to get started."
                            )
                        }
                    }
                    .padding(.vertical, 16)
                    .padding(.bottom, 80)
                }
            }
            .background(Color.sapphoBackground)
            .toolbarBackground(Color.sapphoBackground, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .refreshable {
                await loadData()
            }
            .navigationDestination(for: Audiobook.self) { audiobook in
                AudiobookDetailView(audiobook: audiobook)
            }
        }
        .task {
            await loadData()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await loadData() }
            }
        }
        .onChange(of: networkMonitor.isConnected) { _, connected in
            if connected {
                // Connectivity came back — refresh the feed.
                Task { await loadData() }
            } else {
                // Went offline — drop the spinner and surface downloads immediately.
                isOffline = true
            }
        }
    }

    private func loadData() async {
        feed.activate(account: api?.accountKey)

        // No network path at all — instant offline, show downloads and the
        // saved feed.
        guard networkMonitor.isConnected, let api else {
            isOffline = true
            return
        }

        // Each section loads in parallel with its own deadline and appears
        // as soon as it answers; one slow section no longer holds back (or,
        // by failing, blanks) the others.
        await feed.refresh(fetch: HomeFeedStore.apiFetcher(api))

        // Couldn't reach the server at all: show the offline banner (the
        // saved feed and downloads stay on screen).
        isOffline = feed.allFailedForConnectivity
    }
}

// MARK: - Audiobook Section
struct AudiobookSection: View {
    let title: String
    let audiobooks: [Audiobook]
    var cardSize: CGFloat = 140
    var titleSize: CGFloat = 16
    var showCheckmark: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: titleSize, weight: .bold))
                .foregroundColor(.sapphoTextHigh)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(audiobooks) { audiobook in
                        NavigationLink(value: audiobook) {
                            AudiobookCard(
                                audiobook: audiobook,
                                cardSize: cardSize,
                                showCheckmark: showCheckmark
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

// MARK: - Audiobook Card
struct AudiobookCard: View {
    let audiobook: Audiobook
    var cardSize: CGFloat = 140
    var showCheckmark: Bool = true

    private var progressPercent: Double {
        guard let progress = audiobook.progress,
              let duration = audiobook.duration,
              duration > 0 else { return 0 }
        return Double(progress.position) / Double(duration)
    }

    var body: some View {
        ZStack {
            // Cover image
            CoverImage(audiobookId: audiobook.id, cornerRadius: 0)
                .frame(width: cardSize, height: cardSize)
                .dimmedWhenUnavailable(audiobook)

            // Overlay container
            VStack(spacing: 0) {
                // Top row: checkmark (top-start) and ribbon (top-end)
                HStack(alignment: .top, spacing: 0) {
                    // Completed checkmark (top-left)
                    if showCheckmark && audiobook.progress?.completed == 1 {
                        ZStack {
                            Circle()
                                .fill(Color.sapphoSuccess)
                                .frame(width: 24, height: 24)
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.white)
                        }
                        .padding(6)
                        .accessibilityLabel("Completed")
                    }

                    Spacer()

                    // Reading list ribbon (top-right) - triangle shape
                    if audiobook.isQueued == true {
                        BookmarkRibbon()
                            .fill(Color.sapphoPrimary)
                            .frame(width: 28, height: 28)
                            .accessibilityLabel("In reading list")
                    }
                }

                Spacer()

                // Linked-server tag (bottom-left), remote books only
                if audiobook.isRemote {
                    HStack {
                        audiobook.sourceTag()
                        Spacer(minLength: 0)
                    }
                    .padding(5)
                }

                // Progress bar at bottom
                if progressPercent > 0 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.black.opacity(0.5))
                            Rectangle()
                                .fill(audiobook.progress?.completed == 1 ? Color.sapphoSuccess : Color.sapphoPrimary)
                                .frame(width: geo.size.width * progressPercent)
                        }
                    }
                    .frame(height: 6)
                    .accessibilityLabel("\(Int(progressPercent * 100)) percent complete")
                }
            }
        }
        .frame(width: cardSize, height: cardSize)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(audiobook.title), by \(audiobook.author ?? "Unknown Author")\(audiobook.progress?.completed == 1 ? ", Completed" : progressPercent > 0 ? ", \(Int(progressPercent * 100)) percent complete" : "")\(audiobook.isQueued == true ? ", In reading list" : "")\(audiobook.sourceAccessibilitySuffix)")
        .accessibilityHint("Double tap to view details")
    }
}

// MARK: - Bookmark Ribbon Shape
struct BookmarkRibbon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        // Triangle in top-right corner
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: rect.maxX, y: 0))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

#Preview {
    HomeView(navigationPath: .constant(NavigationPath()))
        .environment(AuthRepository())
        .environment(AudioPlayerService())
}
