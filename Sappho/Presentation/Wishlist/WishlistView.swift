import SwiftUI

/// The server's one wishlist: a field to add a line, then the lines.
struct WishlistView: View {
    @Environment(\.sapphoAPI) private var api
    @Environment(\.dismiss) private var dismiss

    @State private var store = WishlistStore()
    @State private var newText = ""
    @State private var isAdding = false
    @State private var linesAdded = 0
    @FocusState private var isFieldFocused: Bool

    @State private var editing: WishlistItem?
    @State private var editText = ""
    @State private var removing: WishlistItem?
    @State private var opened: Wishlist?
    @State private var showDeleteAlert = false
    @State private var editMode: EditMode = .inactive

    // In three steps: as one expression it is too much for the compiler.
    var body: some View {
        withLineAlerts
            .sheet(item: $opened) { list in
                WishlistSettingsSheet(store: store, opened: list)
            }
            .alert("Delete Wishlist?", isPresented: $showDeleteAlert) {
                Button("Cancel", role: .cancel) { }
                Button("Delete", role: .destructive, action: deleteList)
            } message: {
                Text("All its lines are deleted too. This cannot be undone.")
            }
            .alert("Something went wrong", isPresented: isPresent($store.error)) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(store.error ?? "")
            }
            .task { await load() }
            // Deleted, or made private for this person meanwhile.
            .onChange(of: store.list == nil) { _, isGone in
                if isGone { dismiss() }
            }
    }

    private var withLineAlerts: some View {
        screen
            .alert("Edit Line", isPresented: isPresent($editing), presenting: editing) { item in
                TextField("Book or author", text: $editText)
                Button("Cancel", role: .cancel) { }
                Button("Save") { save(item) }
                    .disabled(WishlistStore.trim(editText).isEmpty)
            }
            .alert("Remove this line?", isPresented: isPresent($removing), presenting: removing) { item in
                Button("Cancel", role: .cancel) { }
                Button("Remove", role: .destructive) { remove(item) }
            } message: { item in
                Text(item.text)
            }
    }

    private var screen: some View {
        Group {
            if let list = store.list {
                content(list)
            } else {
                LoadingView()
            }
        }
        .background(Color.sapphoBackground)
        .navigationTitle(store.list?.name ?? "Wishlist")
        .navigationBarTitleDisplayMode(.large)
        .toolbarBackground(Color.sapphoBackground, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar { toolbar }
    }

    /// Offline, no list, or an older server: there is nothing to show here.
    private func load() async {
        await store.load(from: api)
        if store.list == nil { dismiss() }
    }

    private func deleteList() {
        Task { _ = await store.delete() }
    }

    private func save(_ item: WishlistItem) {
        Task { _ = await store.edit(item, text: editText) }
    }

    private func remove(_ item: WishlistItem) {
        Task { _ = await store.remove(item) }
    }

    /// The field stays above the list, so a new line at its end can scroll into view.
    private func content(_ list: Wishlist) -> some View {
        VStack(spacing: 0) {
            addRow
                .padding(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
            ScrollViewReader { scroll in
                lines(list)
                    .onChange(of: linesAdded) {
                        guard let last = list.items.last else { return }
                        withAnimation { scroll.scrollTo(last.id, anchor: .bottom) }
                    }
            }
        }
    }

    private func lines(_ list: Wishlist) -> some View {
        List {
            if list.items.isEmpty {
                Text("Nothing here yet. Type the name of a book above.")
                    .font(.sapphoBody)
                    .foregroundColor(.sapphoTextMuted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                    .listRowBackground(Color.sapphoBackground)
                    .listRowSeparator(.hidden)
            }

            ForEach(list.items) { item in
                row(item, showsName: list.isPublic)
            }
            .onMove(perform: list.canManage ? move : nil)

            // Room for the mini player
            Color.clear
                .frame(height: 80)
                .listRowBackground(Color.sapphoBackground)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, $editMode)
        .refreshable { await store.load(from: api) }
    }

    private func row(_ item: WishlistItem, showsName: Bool) -> some View {
        WishlistRow(
            item: item,
            showsName: showsName,
            onEdit: { startEditing(item) },
            onRemove: { removing = item }
        )
        .listRowBackground(Color.sapphoSurface)
        .listRowSeparatorTint(.sapphoBorder)
    }

    private var addRow: some View {
        HStack(spacing: 12) {
            TextField("Add a book or author", text: $newText)
                .font(.sapphoBody)
                .foregroundColor(.sapphoTextHigh)
                .focused($isFieldFocused)
                .submitLabel(.done)
                .onSubmit(add)
                .padding(12)
                .background(Color.sapphoSurface)
                .cornerRadius(10)

            Button("Add", action: add)
                .font(.sapphoSubheadline)
                .foregroundColor(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Color.sapphoPrimary.opacity(canAdd ? 1 : 0.4))
                .cornerRadius(10)
                .buttonStyle(.plain)
                .disabled(!canAdd)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if let list = store.list, list.canManage {
            ToolbarItem(placement: .primaryAction) {
                if editMode == .active {
                    Button("Done") { withAnimation { editMode = .inactive } }
                } else {
                    Menu {
                        Button {
                            opened = list
                        } label: {
                            Label("Settings", systemImage: "gearshape")
                        }
                        if list.items.count > 1 {
                            Button {
                                withAnimation { editMode = .active }
                            } label: {
                                Label("Change Order", systemImage: "arrow.up.arrow.down")
                            }
                        }
                        Button(role: .destructive) {
                            showDeleteAlert = true
                        } label: {
                            Label("Delete Wishlist", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Wishlist options")
                }
            }
        }
    }

    private var canAdd: Bool { !WishlistStore.trim(newText).isEmpty && !isAdding }

    /// The text is cleared only once it is saved, and the field stays ready.
    private func add() {
        guard canAdd else { return }
        isAdding = true
        Task {
            if await store.add(newText) {
                newText = ""
                linesAdded += 1
            }
            isAdding = false
            isFieldFocused = true
        }
    }

    private func startEditing(_ item: WishlistItem) {
        editText = item.text
        editing = item
    }

    private func move(from source: IndexSet, to destination: Int) {
        Task { _ = await store.move(from: source, to: destination) }
    }

    private func isPresent<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

/// For `.sheet(item:)`: there is only ever one.
extension Wishlist: Identifiable {
    var id: Int { 1 }
}

private struct WishlistRow: View {
    @Environment(\.editMode) private var editMode
    let item: WishlistItem
    let showsName: Bool
    let onEdit: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.text)
                    .font(.sapphoBody)
                    .foregroundColor(.sapphoTextHigh)
                if showsName, let name = item.addedBy {
                    Text(name)
                        .font(.sapphoSmall)
                        .foregroundColor(.sapphoTextMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            if item.canEdit && editMode?.wrappedValue != .active {
                Menu {
                    Button(action: onEdit) { Label("Edit", systemImage: "pencil") }
                    Button(role: .destructive, action: onRemove) { Label("Remove", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.sapphoBody)
                        .foregroundColor(.sapphoTextMuted)
                        .frame(width: 44, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Options for \(item.text)")
            }
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if item.canEdit {
                Button("Remove", action: onRemove).tint(.sapphoError)
                Button("Edit", action: onEdit).tint(.sapphoPrimary)
            }
        }
    }
}
