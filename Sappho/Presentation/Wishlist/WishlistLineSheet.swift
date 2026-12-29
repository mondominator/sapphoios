import SwiftUI

/// Changes the text of one line. It closes only once that is saved, so what was
/// typed is never lost.
struct WishlistLineSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: WishlistStore
    let item: WishlistItem

    @State private var text: String
    @State private var isSaving = false
    @State private var error: String?
    @FocusState private var isFocused: Bool

    init(store: WishlistStore, item: WishlistItem) {
        self.store = store
        self.item = item
        _text = State(initialValue: item.text)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Book or author", text: $text, axis: .vertical)
                        .accessibilityLabel("Book or author")
                        .focused($isFocused)
                } footer: {
                    if let error {
                        Text(error)
                            .font(.sapphoDetail)
                            .foregroundColor(.sapphoError)
                            .announces(error)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.sapphoBackground)
            .navigationTitle("Edit Line")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.sapphoSurface, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await save() }
                    }
                    .disabled(WishlistStore.trim(text).isEmpty || isSaving)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { isFocused = true }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        if await store.edit(item, text: text) {
            dismiss()
        } else {
            error = store.error
            store.error = nil
        }
    }
}
