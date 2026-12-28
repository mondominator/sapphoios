import SwiftUI

struct SearchView: View {
    @Environment(\.sapphoAPI) private var api
    @State private var searchText = ""
    @State private var bookResults: [Audiobook] = []
    @State private var seriesResults: [SeriesInfo] = []
    @State private var authorResults: [AuthorInfo] = []
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var cachedSeries: [SeriesInfo]?
    @State private var cachedAuthors: [AuthorInfo]?

    private var hasResults: Bool {
        !bookResults.isEmpty || !seriesResults.isEmpty || !authorResults.isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Custom search bar (matches Android)
                SearchBar(text: $searchText, onClear: {
                    searchText = ""
                    bookResults = []
                    seriesResults = []
                    authorResults = []
                })
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                // Content
                Group {
                    if isSearching && !hasResults {
                        SearchSkeletonView()
                    } else if !hasResults && !searchText.isEmpty && !isSearching {
                        VStack(spacing: 16) {
                            EmptyStateView(
                                icon: "magnifyingglass",
                                title: "No Results",
                                message: "Try searching with different keywords or browse the library"
                            )
                            Button {
                                searchText = ""
                                bookResults = []
                                seriesResults = []
                                authorResults = []
                            } label: {
                                Text("Clear search")
                                    .font(.sapphoDetailMedium)
                                    .growTapArea(12, 14)
                            }
                            .trimTapArea(12, 14)
                            .foregroundColor(.sapphoPrimary)
                        }
                    } else if !hasResults && searchText.isEmpty {
                        EmptyStateView(
                            icon: "magnifyingglass",
                            title: "Search",
                            message: "Search for books, series, or authors"
                        )
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 16) {
                                // Books Section
                                if !bookResults.isEmpty {
                                    SearchSection(title: "Books", count: bookResults.count) {
                                        ForEach(bookResults.prefix(8)) { audiobook in
                                            NavigationLink(value: audiobook) {
                                                BookSearchResult(audiobook: audiobook)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }

                                // Series Section
                                if !seriesResults.isEmpty {
                                    SearchSection(title: "Series", count: seriesResults.count) {
                                        ForEach(seriesResults.prefix(5)) { series in
                                            NavigationLink {
                                                FilteredBooksView(
                                                    title: series.series,
                                                    filterType: .series(series.series)
                                                )
                                            } label: {
                                                SeriesSearchResult(series: series)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }

                                // Authors Section
                                if !authorResults.isEmpty {
                                    SearchSection(title: "Authors", count: authorResults.count) {
                                        ForEach(authorResults.prefix(5)) { author in
                                            NavigationLink {
                                                FilteredBooksView(
                                                    title: author.author,
                                                    filterType: .author(author.author)
                                                )
                                            } label: {
                                                AuthorSearchResult(author: author)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            .padding(16)
                            .padding(.bottom, 100)
                        }
                        .navigationDestination(for: Audiobook.self) { audiobook in
                            AudiobookDetailView(audiobook: audiobook)
                        }
                    }
                }
            }
            .background(Color.sapphoBackground)
        }
        .onChange(of: searchText) { _, newValue in
            // Debounce search by 300ms
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                await search(query: newValue)
            }
        }
    }

    private func search(query: String) async {
        guard !query.isEmpty else {
            bookResults = []
            seriesResults = []
            authorResults = []
            return
        }

        isSearching = true

        do {
            async let books = api?.getAudiobooks(search: query)

            if cachedSeries == nil {
                cachedSeries = try? await api?.getSeries()
            }
            if cachedAuthors == nil {
                cachedAuthors = try? await api?.getAuthors()
            }

            bookResults = try await books ?? []

            let queryLower = query.lowercased()
            seriesResults = (cachedSeries ?? []).filter { $0.series.lowercased().contains(queryLower) }
            authorResults = (cachedAuthors ?? []).filter { $0.author.lowercased().contains(queryLower) }
        } catch {
            print("Search error: \(error)")
        }

        isSearching = false
        if !Task.isCancelled {
            VoiceOver.announce(SpokenText.searchResults(
                books: bookResults.count,
                series: seriesResults.count,
                authors: authorResults.count
            ))
        }
    }
}

// MARK: - Custom Search Bar

struct SearchBar: View {
    @Binding var text: String
    let onClear: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.sapphoIconTiny)
                .foregroundColor(.sapphoTextMuted)
                .accessibilityHidden(true)

            TextField("Search books, series, authors...", text: $text)
                .accessibilityLabel("Search books, series and authors")
                .font(.sapphoSubheadline)
                .foregroundColor(.sapphoTextHigh)
                .focused($isFocused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            if !text.isEmpty {
                Button {
                    onClear()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.sapphoIconTiny)
                        .foregroundColor(.sapphoTextMuted)
                        .growTapArea(13, 13)
                }
                .trimTapArea(13, 13)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
        .background(Color.sapphoSurfaceSlate)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: - Search Skeleton

struct SearchSkeletonView: View {
    @State private var shimmerPhase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shimmerGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(0.05),
                Color.white.opacity(0.15),
                Color.white.opacity(0.05)
            ],
            startPoint: .init(x: shimmerPhase - 0.5, y: 0.5),
            endPoint: .init(x: shimmerPhase + 0.5, y: 0.5)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Section header skeleton
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.sapphoSurface)
                .frame(width: 80, height: 14)
                .overlay(shimmerGradient)

            // Result row skeletons
            ForEach(0..<5, id: \.self) { _ in
                HStack(spacing: 12) {
                    // Cover skeleton
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.sapphoSurface)
                        .frame(width: 48, height: 48)
                        .overlay(shimmerGradient)

                    VStack(alignment: .leading, spacing: 6) {
                        // Title skeleton
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.sapphoSurface)
                            .frame(height: 12)
                            .frame(maxWidth: .infinity)
                            .overlay(shimmerGradient)

                        // Subtitle skeleton
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.sapphoSurface)
                            .frame(width: 120, height: 10)
                            .overlay(shimmerGradient)
                    }
                }
                .padding(8)
            }
        }
        .padding(16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Searching")
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                shimmerPhase = 2
            }
        }
    }
}

// MARK: - Search Section
struct SearchSection<Content: View>: View {
    let title: String
    let count: Int
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.sapphoHeadline)
                    .foregroundColor(.sapphoTextHigh)

                Text("(\(count))")
                    .font(.sapphoCaption)
                    .foregroundColor(.sapphoTextMuted)
            }
            .spoken(as: "\(title), \(SpokenText.count(count, "result"))")
            .accessibilityAddTraits(.isHeader)

            VStack(spacing: 8) {
                content
            }
        }
    }
}

// MARK: - Book Search Result
struct BookSearchResult: View {
    let audiobook: Audiobook

    var body: some View {
        AdaptiveStack(spacing: 12) {
            CoverImage(audiobookId: audiobook.id, cornerRadius: 6)
                .frame(width: 48, height: 48)
                .dimmedWhenUnavailable(audiobook)

            VStack(alignment: .leading, spacing: 2) {
                AdaptiveStack(spacing: 6) {
                    Text(audiobook.title)
                        .font(.sapphoDetailMedium)
                        .foregroundColor(.sapphoTextHigh)
                        .adaptiveLineLimit(1)
                    audiobook.sourceTag(style: .inline)
                        .layoutPriority(-1)
                }

                AdaptiveStack(spacing: 4) {
                    if let author = audiobook.author {
                        Text(author)
                    }
                    if let series = audiobook.series {
                        UsualSizeOnly { Text("-") }
                        Text(series)
                    }
                }
                .font(.sapphoTinyDetail)
                .foregroundColor(.sapphoTextMuted)
                .adaptiveLineLimit(1)
            }

            UsualSizeOnly {
                Spacer()

                Image(systemName: "chevron.right")
                    .font(.sapphoIconMini)
                    .foregroundColor(.sapphoTextMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.sapphoSurface)
        .cornerRadius(8)
        .spoken(as: SpokenText.book(audiobook, details: [.series]))
    }
}

// MARK: - Series Search Result
struct SeriesSearchResult: View {
    let series: SeriesInfo

    var body: some View {
        AdaptiveStack(spacing: 12) {
            Image(systemName: "books.vertical.fill")
                .font(.sapphoIconSmall)
                .foregroundColor(.white)
                .frame(width: 48, height: 48)
                .background(Color.sapphoBorder)
                .cornerRadius(6)

            Text(series.series)
                .font(.sapphoDetailMedium)
                .foregroundColor(.sapphoTextHigh)
                .adaptiveLineLimit(1)

            UsualSizeOnly {
                Spacer()

                Image(systemName: "chevron.right")
                    .font(.sapphoIconMini)
                    .foregroundColor(.sapphoTextMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.sapphoSurface)
        .cornerRadius(8)
        .spoken(as: "\(series.series), \(SpokenText.count(series.bookCount, "book"))")
    }
}

// MARK: - Author Search Result
struct AuthorSearchResult: View {
    let author: AuthorInfo

    var body: some View {
        AdaptiveStack(spacing: 12) {
            Image(systemName: "person.fill")
                .font(.sapphoIconSmall)
                .foregroundColor(.white)
                .frame(width: 48, height: 48)
                .background(Color.sapphoBorder)
                .cornerRadius(6)

            Text(author.author)
                .font(.sapphoDetailMedium)
                .foregroundColor(.sapphoTextHigh)
                .adaptiveLineLimit(1)

            UsualSizeOnly {
                Spacer()

                Image(systemName: "chevron.right")
                    .font(.sapphoIconMini)
                    .foregroundColor(.sapphoTextMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.sapphoSurface)
        .cornerRadius(8)
        .spoken(as: "\(author.author), \(SpokenText.count(author.bookCount, "book"))")
    }
}

#Preview {
    SearchView()
        .environment(AuthRepository())
        .environment(AudioPlayerService())
}
