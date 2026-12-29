import SwiftUI

/// Makes the wishlist, or changes the name and visibility of `opened`. Admins only.
struct WishlistSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: WishlistStore
    private let opened: Wishlist?

    private static let publicWords = """
    Everyone with an account on this Sappho can see it and add to it. \
    Only admins can change its name, its order or other people's lines.
    """

    @State private var name: String
    @State private var isPublic: Bool
    @State private var isSaving = false
    @State private var error: String?

    init(store: WishlistStore, opened: Wishlist? = nil) {
        self.store = store
        self.opened = opened
        _name = State(initialValue: opened?.name ?? "Wishlist")
        _isPublic = State(initialValue: opened?.isPublic ?? false)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .accessibilityLabel("Name")
                } footer: {
                    if opened == nil {
                        Text("""
                        A list of books to look out for. There is one for this Sappho, \
                        and any admin can manage it.
                        """)
                    }
                }

                Section {
                    Toggle("Public Wishlist", isOn: $isPublic)
                } footer: {
                    Text(isPublic ? Self.publicWords : "Only admins can see this wishlist.")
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
            .navigationTitle(opened == nil ? "New Wishlist" : "Wishlist Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.sapphoSurface, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(opened == nil ? "Create" : "Save") {
                        Task { await save() }
                    }
                    .disabled(WishlistStore.trim(name).isEmpty || isSaving)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        let saved: Bool
        if let opened {
            saved = await store.saveSettings(name: name, isPublic: isPublic, opened: opened)
        } else {
            saved = await store.create(name: name, isPublic: isPublic)
        }
        if saved {
            dismiss()
        } else {
            error = store.error
            store.error = nil
        }
    }
}
