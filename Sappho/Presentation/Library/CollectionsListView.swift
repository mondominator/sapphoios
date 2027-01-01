import SwiftUI

struct CollectionsListView: View {
    @Environment(\.sapphoAPI) private var api
    @State private var collections: [Collection] = []
    @State private var load = ListLoadState()
    @State private var showCreateSheet = false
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
            CollectionFormSheet(onSave: createCollection)
        }
        .sheet(isPresented: $showCreateWishlist) {
            WishlistSettingsSheet(store: wishlist)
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

    private func createCollection(_ form: CollectionForm) async throws {
        _ = try await api?.createCollection(
            name: form.name,
            description: form.descriptionToSend,
            isPublic: form.isPublic,
            allowAdds: form.allowAddsToSend
        )
        Task { await loadData() }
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

/// Makes a collection, or changes the one `editing`.
struct CollectionFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let isNew: Bool
    /// Only the owner decides who sees the collection and who adds to it.
    private let isOwner: Bool
    private let onSave: @MainActor (CollectionForm) async throws -> Void

    @State private var form: CollectionForm
    @State private var isSaving = false
    @State private var error: String?

    init(editing stored: CollectionDetail? = nil, onSave: @escaping @MainActor (CollectionForm) async throws -> Void) {
        isNew = stored == nil
        isOwner = stored == nil || stored?.isOwner == 1
        self.onSave = onSave
        _form = State(initialValue: CollectionForm(editing: stored))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Collection Name", text: $form.name)
                        .accessibilityLabel("Collection Name")
                    TextField("Description (optional)", text: $form.description, axis: .vertical)
                        .accessibilityLabel("Description, optional")
                        .lineLimit(3...6)
                }

                if isOwner {
                    Section {
                        Toggle("Public Collection", isOn: $form.isPublic)
                    } footer: {
                        Text("Public collections can be viewed by other users.")
                    }

                    if form.isPublic {
                        Section {
                            Toggle("Let others add books", isOn: $form.allowAdds)
                        } footer: {
                            Text(form.allowAdds
                                ? "Everyone can add books and remove the ones they added"
                                : "Everyone can see it, only you can change it")
                        }
                    }
                }

                if let error {
                    Section {
                        Text(error)
                            .font(.sapphoDetail)
                            .foregroundColor(.sapphoError)
                            .announces(error)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.sapphoBackground)
            .navigationTitle(isNew ? "New Collection" : "Edit Collection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.sapphoSurface, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Create" : "Save") {
                        Task { await save() }
                    }
                    .disabled(form.name.isEmpty || isSaving)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        error = nil
        do {
            try await onSave(form)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct CollectionDetailView: View {
    @Environment(\.sapphoAPI) private var api
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthRepository.self) private var authRepository
    let collection: Collection

    @State private var collectionDetail: CollectionDetail?
    @State private var load = ListLoadState()
    /// A failed delete/remove. Shown as an alert so it is seen over a loaded list.
    @State private var actionError: String?
    @State private var showDeleteAlert = false
    @State private var showEditSheet = false
    @State private var bookToRemove: Audiobook?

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
                    VStack(spacing: 16) {
                        accessLabel(detail)
                            .padding(.top, 16)
                        EmptyStateView(
                            icon: "folder",
                            title: "Empty Collection",
                            message: "Add audiobooks to this collection from the book detail page."
                        )
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            accessLabel(detail)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            ForEach(detail.books) { audiobook in
                                HStack(spacing: 4) {
                                    NavigationLink {
                                        AudiobookDetailView(audiobook: audiobook)
                                    } label: {
                                        BookListItem(audiobook: audiobook)
                                    }
                                    .buttonStyle(.plain)

                                    if CollectionAccess.isAllowed(audiobook.canRemove, isOwner: detail.isOwner,
                                                                  isAdmin: authRepository.isAdmin) {
                                        removeButton(audiobook)
                                    }
                                }
                            }
                        }
                        .padding(16)
                        .padding(.bottom, 100)
                    }
                }
            }
        }
        .background(Color.sapphoBackground)
        .navigationTitle(collectionDetail?.name ?? collection.name)
        .navigationBarTitleDisplayMode(.large)
        .toolbarBackground(Color.sapphoBackground, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            if collection.isOwner == 1 || authRepository.isAdmin {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            showEditSheet = true
                        } label: {
                            Label("Edit Collection", systemImage: "pencil")
                        }
                        .disabled(collectionDetail == nil)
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
        .sheet(isPresented: $showEditSheet) {
            CollectionFormSheet(editing: collectionDetail, onSave: saveCollection)
        }
        .alert("Remove from Collection?", isPresented: Binding(
            get: { bookToRemove != nil },
            set: { if !$0 { bookToRemove = nil } }
        ), presenting: bookToRemove) { audiobook in
            Button("Cancel", role: .cancel) { }
            Button("Remove", role: .destructive) {
                Task { await remove(audiobook) }
            }
        } message: { audiobook in
            Text("\"\(audiobook.title)\" stays in the library.")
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

    @ViewBuilder
    private func accessLabel(_ detail: CollectionDetail) -> some View {
        if let label = CollectionAccess.label(isPublic: detail.isPublic, allowAdds: detail.allowAdds) {
            Text(label)
                .font(.sapphoSmall)
                .foregroundColor(.sapphoTextMuted)
        }
    }

    private func removeButton(_ audiobook: Audiobook) -> some View {
        Button {
            bookToRemove = audiobook
        } label: {
            Image(systemName: "minus.circle")
                .font(.sapphoIconSmall)
                .foregroundColor(.sapphoError)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(audiobook.title) from the collection")
    }

    private func saveCollection(_ form: CollectionForm) async throws {
        try await api?.updateCollection(
            id: collection.id,
            name: form.name,
            description: form.descriptionToSend,
            isPublic: form.isPublic,
            allowAdds: form.allowAddsToSend
        )
        Task { await loadData() }
    }

    private func remove(_ audiobook: Audiobook) async {
        do {
            try await api?.removeFromCollection(collectionId: collection.id, audiobookId: audiobook.id)
            await loadData()
        } catch {
            actionError = error.localizedDescription
        }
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
