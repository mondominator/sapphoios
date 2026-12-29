import SwiftUI

struct AuthorsListView: View {
    @Environment(\.sapphoAPI) private var api
    @State private var authors: [AuthorInfo] = []
    @State private var allBooks: [Audiobook] = []
    @State private var load = ListLoadState()

    var body: some View {
        Group {
            if load.showsSpinner {
                LoadingView()
            } else if let error = load.blockingError {
                ErrorView(message: error) {
                    Task { await loadData() }
                }
            } else if authors.isEmpty {
                EmptyStateView(
                    icon: "person.2",
                    title: "No Authors",
                    message: "Your library doesn't have any authors yet."
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(authors) { authorInfo in
                            let authorBooks = allBooks.filter { $0.author == authorInfo.author }

                            NavigationLink {
                                FilteredBooksView(
                                    title: authorInfo.author,
                                    filterType: .author(authorInfo.author)
                                )
                            } label: {
                                AuthorCard(
                                    authorInfo: authorInfo,
                                    books: authorBooks
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 100)
                }
                .refreshable {
                    await loadData()
                }
            }
        }
        .background(Color.sapphoBackground)
        .task {
            await loadData()
        }
    }

    private func loadData() async {
        load.begin()

        do {
            async let authorsData = api?.getAuthors()
            async let booksData = api?.getAllAudiobooks()

            authors = try await authorsData ?? []
            allBooks = try await booksData ?? []

            // Sort authors by book count (descending)
            authors.sort { $0.bookCount > $1.bookCount }
        } catch {
            load.failed(error.localizedDescription)
        }

        load.end()
    }
}

struct AuthorCard: View {
    @Environment(\.sapphoAPI) private var api
    let authorInfo: AuthorInfo
    let books: [Audiobook]

    private var totalDuration: Int {
        books.compactMap { $0.duration }.reduce(0, +)
    }

    private var completedCount: Int {
        books.filter { $0.progress?.completed == 1 }.count
    }

    private var seriesNames: [String] {
        Array(Set(books.compactMap { $0.series })).prefix(2).map { $0 }
    }

    private var gradientColors: [Color] {
        let hash = abs(authorInfo.author.hashValue)
        let hue1 = Double(hash % 360) / 360.0
        let hue2 = Double((hash / 360) % 360) / 360.0
        return [
            Color(hue: hue1, saturation: 0.5, brightness: 0.35),
            Color(hue: hue2, saturation: 0.4, brightness: 0.3)
        ]
    }

    var body: some View {
        HStack(spacing: 16) {
            // Author info
            VStack(alignment: .leading, spacing: 4) {
                Text(authorInfo.author)
                    .font(.sapphoSubheadline)
                    .foregroundColor(.sapphoTextHigh)
                    .adaptiveLineLimit(2)

                if !seriesNames.isEmpty {
                    Text(seriesNames.joined(separator: ", "))
                        .font(.sapphoSmall)
                        .foregroundColor(.sapphoTextMuted)
                        .adaptiveLineLimit(1)
                }

                Spacer().frame(height: 4)

                // Stats row
                AdaptiveStack(spacing: 12, verticalSpacing: 4) {
                    // Book count
                    HStack(spacing: 4) {
                        Image(systemName: "book.closed.fill")
                            .font(.sapphoIconMini)
                            .foregroundColor(.sapphoPrimary)
                        Text("\(authorInfo.bookCount)")
                            .font(.sapphoSmall)
                            .foregroundColor(.sapphoTextMuted)
                    }

                    // Duration
                    HStack(spacing: 4) {
                        Image(systemName: "clock")
                            .font(.sapphoIconMini)
                            .foregroundColor(.sapphoPrimary)
                        Text("\(totalDuration / 3600)h")
                            .font(.sapphoSmall)
                            .foregroundColor(.sapphoTextMuted)
                    }

                    // Completed
                    if completedCount > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.sapphoIconMini)
                                .foregroundColor(.sapphoSuccess)
                            Text("\(completedCount)/\(authorInfo.bookCount)")
                                .font(.sapphoSmall)
                                .foregroundColor(.sapphoSuccess)
                        }
                    }
                }
            }

            UsualSizeOnly {
                Spacer()

                Image(systemName: "chevron.right")
                    .font(.sapphoDetail)
                    .foregroundColor(.sapphoTextMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            LinearGradient(colors: gradientColors, startPoint: .leading, endPoint: .trailing)
        )
        .background(Color.sapphoSurface)
        .cornerRadius(16)
        .spoken(as: SpokenText.author(
            authorInfo,
            series: seriesNames,
            totalDuration: totalDuration,
            completed: completedCount
        ))
    }
}

#Preview {
    NavigationStack {
        AuthorsListView()
    }
    .environment(AuthRepository())
}
