import SwiftUI

struct ReadingListView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.sapphoAPI) private var api
    @State private var books: [Audiobook] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var sortOption: String = "custom"
    @State private var editMode: EditMode = .inactive

    private let sortOptions = [
        ("custom", "Custom"),
        ("title", "Title"),
        ("date_added", "Date Added")
    ]

    var body: some View {
        Group {
            if isLoading {
                LoadingView()
            } else if let error = errorMessage {
                ErrorView(message: error) {
                    Task { await loadData() }
                }
            } else if books.isEmpty {
                EmptyStateView(
                    icon: "list.bullet",
                    title: "Nothing Up Next",
                    message: "Add audiobooks to your reading list from the book detail page."
                )
            } else {
                VStack(spacing: 0) {
                    // Sort picker
                    AdaptiveStack {
                        Text("Sort by")
                            .font(.sapphoCaption)
                            .foregroundColor(.sapphoTextMuted)
                            .accessibilityHidden(true)

                        Picker("Sort", selection: $sortOption) {
                            ForEach(sortOptions, id: \.0) { option in
                                Text(option.1).tag(option.0)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(.sapphoPrimary)
                        // Else larger text breaks in the middle of the word.
                        .fixedSize(horizontal: typeSize > .large && !typeSize.isAccessibilitySize, vertical: false)
                        .accessibilityValue(sortOptions.first { $0.0 == sortOption }?.1 ?? "")

                        UsualSizeOnly { Spacer() }

                        if sortOption == "custom" {
                            Button {
                                withAnimation {
                                    editMode = editMode == .active ? .inactive : .active
                                }
                            } label: {
                                Text(editMode == .active ? "Done" : "Reorder")
                                    .font(.sapphoSubheadline)
                                    .growTapArea(8, 13)
                            }
                            .trimTapArea(8, 13)
                            .foregroundColor(.sapphoPrimary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)

                    List {
                        ForEach(Array(books.enumerated()), id: \.element.id) { index, audiobook in
                            NavigationLink {
                                AudiobookDetailView(audiobook: audiobook)
                            } label: {
                                ReadingListRow(audiobook: audiobook, position: index + 1)
                            }
                            .listRowBackground(Color.sapphoSurface)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    Task { await removeBook(audiobook) }
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                            .accessibilityActions {
                                if sortOption == "custom" {
                                    if index > 0 {
                                        Button("Move up") { move(audiobook, from: index, by: -1) }
                                    }
                                    if index < books.count - 1 {
                                        Button("Move down") { move(audiobook, from: index, by: 1) }
                                    }
                                }
                            }
                        }
                        .onMove(perform: sortOption == "custom" ? moveBooks : nil)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .contentMargins(.bottom, 100, for: .scrollContent)
                    .environment(\.editMode, $editMode)
                }
            }
        }
        .background(Color.sapphoBackground)
        .navigationTitle("Reading List")
        .navigationBarTitleDisplayMode(.large)
        .toolbarBackground(Color.sapphoBackground, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .task {
            await loadData()
        }
        .refreshable {
            await loadData()
        }
        .onChange(of: sortOption) { _, _ in
            editMode = .inactive
            Task { await loadData() }
        }
    }

    private func loadData() async {
        isLoading = books.isEmpty
        errorMessage = nil

        do {
            books = try await api?.getFavorites(sort: sortOption) ?? []
        } catch {
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }

    /// Dragging, for people who cannot drag.
    private func move(_ audiobook: Audiobook, from index: Int, by step: Int) {
        // onMove counts the place before the row is taken out.
        moveBooks(from: IndexSet(integer: index), to: step > 0 ? index + 2 : index - 1)
        VoiceOver.announce("\(audiobook.title), now number \(index + step + 1)")
    }

    private func moveBooks(from source: IndexSet, to destination: Int) {
        books.move(fromOffsets: source, toOffset: destination)

        // Send new order to server
        let order = books.map { $0.id }
        Task {
            do {
                try await api?.reorderFavorites(order: order)
            } catch {
                print("Failed to reorder: \(error)")
                // Reload to restore server state
                await loadData()
            }
        }
    }

    private func removeBook(_ audiobook: Audiobook) async {
        // Optimistic removal
        withAnimation {
            books.removeAll { $0.id == audiobook.id }
        }

        do {
            try await api?.removeFavorite(audiobookId: audiobook.id)
            VoiceOver.announce("Removed from reading list")
        } catch {
            print("Failed to remove: \(error)")
            await loadData()
        }
    }
}

// MARK: - Reading List Row
struct ReadingListRow: View {
    @Environment(\.sapphoAPI) private var api
    let audiobook: Audiobook
    let position: Int

    private var progressPercent: Double? {
        guard let progress = audiobook.progress,
              let duration = audiobook.duration,
              duration > 0 else { return nil }
        return Double(progress.position) / Double(duration)
    }

    var body: some View {
        AdaptiveStack(spacing: 12) {
            // Position number
            Text("\(position)")
                .font(.sapphoSubheadlineRounded)
                .foregroundColor(.sapphoPrimary)
                .frame(minWidth: 28)

            // Cover
            CoverImage(audiobookId: audiobook.id)
                .frame(width: 56, height: 56)
                .cornerRadius(6)
                .dimmedWhenUnavailable(audiobook)

            // Info
            VStack(alignment: .leading, spacing: 3) {
                AdaptiveStack(spacing: 6) {
                    Text(audiobook.title)
                        .font(.sapphoSubheadline)
                        .foregroundColor(.sapphoTextHigh)
                        .adaptiveLineLimit(1)
                    audiobook.sourceTag(style: .inline)
                        .layoutPriority(-1)
                }

                AdaptiveStack(spacing: 8) {
                    if let author = audiobook.author {
                        Text(author)
                            .adaptiveLineLimit(1)
                    }

                    if let duration = audiobook.duration {
                        UsualSizeOnly { Text("·") }
                        Text(formatDuration(duration))
                    }
                }
                .font(.sapphoSmall)
                .foregroundColor(.sapphoTextMuted)

                // Progress bar if started
                if let percent = progressPercent, percent > 0 {
                    ProgressView(value: percent)
                        .tint(.sapphoPrimary)
                        .scaleEffect(y: 0.5)
                }
            }

            UsualSizeOnly { Spacer() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .spoken(as: SpokenText.book(audiobook, details: [.duration], leading: "Number \(position)", inReadingList: true))
    }

}

#Preview {
    NavigationStack {
        ReadingListView()
    }
    .environment(AuthRepository())
}
