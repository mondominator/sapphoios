import SwiftUI

struct CollectionsListView: View {
    @Environment(\.sapphoAPI) private var api
    @State private var collections: [Collection] = []
    @State private var load = ListLoadState()
    /// A failed create/delete. Shown as an alert so it is seen over a loaded list.
    @State private var actionError: String?
    @State private var showCreateSheet = false
    @State private var newCollectionName = ""
    @State private var newCollectionDescription = ""
    @State private var newCollectionIsPublic = false
    @State private var wishlist = WishlistStore()
    @State private var showCreateWishlist = false

    var body: some View {
        Group {
            if load.showsSpinner {
                LoadingView()
            } else if let error = load.blockingError {
                ErrorView(message: error) {
                    Task { await loadData() }
                }
            } else if collections.isEmpty && wishlist.list == nil {
                VStack(spacing: 16) {
                    EmptyStateView(
                        icon: "folder",
                        title: "No Collections",
                        message: "Create a collection to organize your audiobooks."
                    )
                    Button("Create Collection") {
                        showCreateSheet = true
                    }
                    .buttonStyle(SapphoPrimaryButtonStyle())
                    if wishlist.canCreate {
                        Button("Create Wishlist") {
                            showCreateWishlist = true
                        }
                        .font(.sapphoSubheadline)
                        .foregroundColor(.sapphoPrimary)
                        .padding(.vertical, 12)
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        CreateRow(title: "Create New Collection") {
                            showCreateSheet = true
                        }
                        if wishlist.canCreate {
                            CreateRow(title: "Create Wishlist") {
                                showCreateWishlist = true
                            }
                        }

                        if let list = wishlist.list {
                            NavigationLink {
                                WishlistView()
                            } label: {
                                WishlistCard(wishlist: list)
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(collections) { collection in
                            NavigationLink {
                                CollectionDetailView(collection: collection)
                            } label: {
                                CollectionCard(collection: collection)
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
        .sheet(isPresented: $showCreateSheet) {
            CreateCollectionSheet(
                name: $newCollectionName,
                description: $newCollectionDescription,
                isPublic: $newCollectionIsPublic,
                onCreate: {
                    Task {
                        await createCollection()
                    }
                },
                onCancel: {
                    resetCreateForm()
                    showCreateSheet = false
                }
            )
        }
        .sheet(isPresented: $showCreateWishlist) {
            WishlistSettingsSheet(store: wishlist)
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(actionError ?? "")
        }
        .task {
            await loadData()
        }
    }

    private func loadData() async {
        load.begin()
        // Collections do not depend on it: an older server has no wishlist.
        async let wishlistLoaded: Void = wishlist.load(from: api)

        do {
            collections = try await api?.getCollections() ?? []
        } catch {
            load.failed(error.localizedDescription)
        }

        await wishlistLoaded
        load.end()
    }

    private func createCollection() async {
        guard !newCollectionName.isEmpty else { return }

        do {
            let _ = try await api?.createCollection(
                name: newCollectionName,
                description: newCollectionDescription.isEmpty ? nil : newCollectionDescription,
                isPublic: newCollectionIsPublic
            )
            resetCreateForm()
            showCreateSheet = false
            await loadData()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func resetCreateForm() {
        newCollectionName = ""
        newCollectionDescription = ""
        newCollectionIsPublic = false
    }
}

private struct CreateRow: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Image(systemName: "plus.circle.fill")
                    .font(.sapphoIconSmall)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.sapphoSubheadline)
                Spacer()
            }
            .foregroundColor(.sapphoPrimary)
            .padding(16)
            .background(Color.sapphoSurface)
            .cornerRadius(12)
        }
    }
}

struct CollectionCard: View {
    @Environment(\.sapphoAPI) private var api
    let collection: Collection

    var body: some View {
        AdaptiveStack(spacing: 16) {
            // Cover stack or placeholder
            ZStack {
                if let bookIds = collection.bookIds, !bookIds.isEmpty {
                    ForEach(Array(bookIds.prefix(3).reversed().enumerated()), id: \.offset) { index, bookId in
                        let offset = CGFloat(2 - index) * 5
                        CoverImage(audiobookId: bookId)
                            .frame(width: 56, height: 56)
                            .cornerRadius(8)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.sapphoSurface, lineWidth: 1)
                            )
                            .offset(x: offset, y: offset)
                    }
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.sapphoSurfaceElevated)
                        .frame(width: 56, height: 56)
                        .overlay(
                            Image(systemName: "folder.fill")
                                .font(.sapphoIconSmall)
                                .foregroundColor(.sapphoTextMuted)
                        )
                }
            }
            .frame(width: 70, height: 70)

            // Collection info
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(collection.name)
                        .font(.sapphoSubheadline)
                        .foregroundColor(.sapphoTextHigh)
                        .adaptiveLineLimit(2)

                    if collection.isPublic == 1 {
                        Image(systemName: "globe")
                            .font(.sapphoIconMini)
                            .foregroundColor(.sapphoPrimary)
                    }
                }

                if let description = collection.description, !description.isEmpty {
                    Text(description)
                        .font(.sapphoSmall)
                        .foregroundColor(.sapphoTextMuted)
                        .adaptiveLineLimit(2)
                }

                Spacer().frame(height: 4)

                AdaptiveStack(spacing: 12, verticalSpacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: "book.closed.fill")
                            .font(.sapphoIconMini)
                            .foregroundColor(.sapphoPrimary)
                        Text("\(collection.bookCount ?? 0)")
                            .font(.sapphoSmall)
                            .foregroundColor(.sapphoTextMuted)
                    }

                    if let creator = collection.creatorUsername, collection.isOwner != 1 {
                        HStack(spacing: 4) {
                            Image(systemName: "person.fill")
                                .font(.sapphoIconMini)
                                .foregroundColor(.sapphoTextMuted)
                            Text(creator)
                                .font(.sapphoSmall)
                                .foregroundColor(.sapphoTextMuted)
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
        .padding(12)
        .background(Color.sapphoSurface)
        .cornerRadius(12)
        .spoken(as: SpokenText.collection(collection))
    }
}

struct CreateCollectionSheet: View {
    @Binding var name: String
    @Binding var description: String
    @Binding var isPublic: Bool
    let onCreate: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Collection Name", text: $name)
                        .accessibilityLabel("Collection Name")
                    TextField("Description (optional)", text: $description, axis: .vertical)
                        .accessibilityLabel("Description, optional")
                        .lineLimit(3...6)
                }

                Section {
                    Toggle("Public Collection", isOn: $isPublic)
                } footer: {
                    Text("Public collections can be viewed by other users.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.sapphoBackground)
            .navigationTitle("New Collection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.sapphoSurface, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create", action: onCreate)
                        .disabled(name.isEmpty)
                }
            }
        }
        .adaptiveDetent(.medium)
    }
}

struct CollectionDetailView: View {
    @Environment(\.sapphoAPI) private var api
    @Environment(\.dismiss) private var dismiss
    let collection: Collection

    @State private var collectionDetail: CollectionDetail?
    @State private var load = ListLoadState()
    /// A failed create/delete. Shown as an alert so it is seen over a loaded list.
    @State private var actionError: String?
    @State private var showDeleteAlert = false

    var body: some View {
        Group {
            if load.showsSpinner {
                LoadingView()
            } else if let error = load.blockingError {
                ErrorView(message: error) {
                    Task { await loadData() }
                }
            } else if let detail = collectionDetail {
                if detail.books.isEmpty {
                    EmptyStateView(
                        icon: "folder",
                        title: "Empty Collection",
                        message: "Add audiobooks to this collection from the book detail page."
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(detail.books) { audiobook in
                                NavigationLink {
                                    AudiobookDetailView(audiobook: audiobook)
                                } label: {
                                    BookListItem(audiobook: audiobook)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(16)
                        .padding(.bottom, 100)
                    }
                }
            }
        }
        .background(Color.sapphoBackground)
        .navigationTitle(collection.name)
        .navigationBarTitleDisplayMode(.large)
        .toolbarBackground(Color.sapphoBackground, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            if collection.isOwner == 1 {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(role: .destructive) {
                            showDeleteAlert = true
                        } label: {
                            Label("Delete Collection", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .accessibilityLabel("Collection options")
                    }
                }
            }
        }
        .alert("Delete Collection?", isPresented: $showDeleteAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) {
                Task {
                    await deleteCollection()
                }
            }
        } message: {
            Text("This action cannot be undone. The audiobooks will not be deleted.")
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(actionError ?? "")
        }
        .task {
            await loadData()
        }
    }

    private func loadData() async {
        load.begin()

        do {
            collectionDetail = try await api?.getCollection(id: collection.id)
        } catch {
            load.failed(error.localizedDescription)
        }

        load.end()
    }

    private func deleteCollection() async {
        do {
            try await api?.deleteCollection(id: collection.id)
            dismiss()
        } catch {
            actionError = error.localizedDescription
        }
    }
}

#Preview {
    NavigationStack {
        CollectionsListView()
    }
    .environment(AuthRepository())
}
