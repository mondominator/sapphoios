import SwiftUI

/// The server's one wishlist: a field to add a line, then the lines.
struct WishlistView: View {
    @Environment(\.sapphoAPI) private var api
    @Environment(\.dismiss) private var dismiss

    @State private var store = WishlistStore()
    @State private var isAdding = false
    @State private var linesAdded = 0
    @FocusState private var isFieldFocused: Bool

    @State private var editing: WishlistItem?
    @State private var removing: WishlistItem?
    @State private var opened: Wishlist?
    @State private var showDeleteAlert = false
    @State private var editMode: EditMode = .inactive

    // In three steps: as one expression it is too much for the compiler.
    var body: some View {
        withLineForms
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
                guard isGone else { return }
                editing = nil
                dismiss()
            }
    }

    private var withLineForms: some View {
        screen
            .sheet(item: $editing) { item in
                WishlistLineSheet(store: store, item: item)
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
            } else if let reason = store.loadError {
                ErrorView(message: "The wishlist could not be loaded. \(reason)") {
                    Task { await load() }
                }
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

    /// No list, or an older server: there is nothing to show here. Offline, the
    /// screen says so.
    private func load() async {
        await store.load(from: api)
        if store.list == nil && store.loadError == nil { dismiss() }
    }

    private func deleteList() {
        Task { _ = await store.delete() }
    }

    private func remove(_ item: WishlistItem) {
        Task {
            if await store.remove(item) { VoiceOver.announce("\(item.text) removed") }
        }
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
                        withAnimation(Motion.animation(.default)) { scroll.scrollTo(last.id, anchor: .bottom) }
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

            ForEach(Array(list.items.enumerated()), id: \.element.id) { index, item in
                row(item, showsName: list.isPublic)
                    // Dragging, for people who cannot drag.
                    .accessibilityActions {
                        if list.canManage && index > 0 {
                            Button("Move up") { move(from: IndexSet(integer: index), to: index - 1) }
                        }
                        if list.canManage && index < list.items.count - 1 {
                            Button("Move down") { move(from: IndexSet(integer: index), to: index + 2) }
                        }
                    }
            }
            .onMove(perform: list.canManage ? move : nil)

            // Room for the mini player
            Color.clear
                .frame(height: 80)
                .listRowBackground(Color.sapphoBackground)
                .listRowSeparator(.hidden)
                .accessibilityHidden(true)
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
            onEdit: { editing = item },
            onRemove: { removing = item }
        )
        .listRowBackground(Color.sapphoSurface)
        .listRowSeparatorTint(.sapphoBorder)
    }

    private var addRow: some View {
        AdaptiveStack(spacing: 12) {
            TextField("Add a book or author", text: $store.newText)
                .accessibilityLabel("Add a book or author")
                .font(.sapphoBody)
                .foregroundColor(.sapphoTextHigh)
                .focused($isFieldFocused)
                .submitLabel(.done)
                .onSubmit(add)
                .padding(12)
                .contentShape(Rectangle())
                .onTapGesture { isFieldFocused = true }
                .background(Color.sapphoSurface)
                .cornerRadius(10)

            Button(action: add) {
                Text("Add")
                    .font(.sapphoSubheadline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(Color.sapphoPrimaryFill.opacity(canAdd ? 1 : 0.4))
                    .cornerRadius(10)
                    .growTapArea(0, 1)
            }
            .trimTapArea(0, 1)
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

    private var canAdd: Bool { !WishlistStore.trim(store.newText).isEmpty && !isAdding }

    /// The field stays ready for the next line.
    private func add() {
        guard canAdd else { return }
        isAdding = true
        let text = WishlistStore.trim(store.newText)
        Task {
            if await store.addNewText() {
                linesAdded += 1
                VoiceOver.announce("\(text) added")
            }
            isAdding = false
            isFieldFocused = true
        }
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
                        .accessibilityLabel("Added by \(name)")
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
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .padding(.vertical, -4)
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
