import SwiftUI

/// The wishlist as this person sees it, and every change to it. Each change is
/// one request; if it fails, the server's version is loaded again so the screen
/// never shows something that was not saved.
@MainActor
@Observable
final class WishlistStore {
    /// Nil: there is none, it is private for this person, or the server is too old.
    private(set) var list: Wishlist?
    private(set) var canCreate = false
    private(set) var hasLoaded = false
    /// Why the last change failed, in the server's words.
    var error: String?

    private var api: SapphoAPI?

    /// A failed load keeps what is on screen.
    func load(from api: SapphoAPI?) async {
        self.api = api ?? self.api
        if let response = try? await self.api?.getWishlist() {
            show(response)
        }
    }

    func create(name: String, isPublic: Bool) async -> Bool {
        await attempt { self.show(try await $0.createWishlist(name: Self.trim(name), isPublic: isPublic)) }
    }

    /// Sends only what differs from `opened`, the list as it was when the form
    /// was opened: another admin may have changed the rest since.
    func saveSettings(name: String, isPublic: Bool, opened: Wishlist) async -> Bool {
        let newName = Self.trim(name) == opened.name ? nil : Self.trim(name)
        let newVisibility = isPublic == opened.isPublic ? nil : isPublic
        if newName == nil && newVisibility == nil { return true }
        return await attempt { self.show(try await $0.updateWishlist(name: newName, isPublic: newVisibility)) }
    }

    func delete() async -> Bool {
        await attempt {
            try await $0.deleteWishlist()
            self.list = nil
        }
    }

    func add(_ text: String) async -> Bool {
        await attempt { self.list?.items.append(try await $0.addWishlistItem(text: Self.trim(text))) }
    }

    func edit(_ item: WishlistItem, text: String) async -> Bool {
        if Self.trim(text) == item.text { return true }
        return await attempt { api in
            let saved = try await api.updateWishlistItem(id: item.id, text: Self.trim(text))
            if let index = self.list?.items.firstIndex(where: { $0.id == saved.id }) {
                self.list?.items[index] = saved
            }
        }
    }

    func remove(_ item: WishlistItem) async -> Bool {
        await attempt { api in
            try await api.removeWishlistItem(id: item.id)
            self.list?.items.removeAll { $0.id == item.id }
        }
    }

    func move(from source: IndexSet, to destination: Int) async -> Bool {
        guard var items = list?.items else { return false }
        items.move(fromOffsets: source, toOffset: destination)
        list?.items = items
        return await attempt { try await $0.reorderWishlist(itemIds: items.map(\.id)) }
    }

    static func trim(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func show(_ response: WishlistResponse) {
        list = response.wishlist
        canCreate = response.canCreate
        hasLoaded = true
    }

    private func attempt(_ change: (SapphoAPI) async throws -> Void) async -> Bool {
        guard let api else { return false }
        error = nil
        do {
            try await change(api)
            return true
        } catch {
            await load(from: api)
            self.error = error.localizedDescription
            return false
        }
    }
}
