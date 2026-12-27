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
    /// Why the last change failed, in the server's words.
    var error: String?
    /// Why there is nothing on screen. Nil as soon as the server has answered.
    private(set) var loadError: String?
    /// The text in the field for a new line.
    var newText = ""

    private var api: SapphoAPI?
    /// Counts saved changes, to notice a load that is older than one of them.
    private var changesSaved = 0
    /// Adds that failed: the text, and the lines there were when it was sent.
    /// Only the answer may have been lost, so the line can be there all the same.
    private var unconfirmed: [String: Set<Int>] = [:]

    /// A failed load keeps what is on screen.
    func load(from api: SapphoAPI?) async {
        self.api = api ?? self.api
        do {
            try await reload()
        } catch {
            if list == nil { loadError = error.localizedDescription }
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

    /// Adds what is in the field. The field is cleared once that is saved,
    /// unless something else was typed meanwhile.
    func addNewText() async -> Bool {
        let sent = newText
        guard await add(sent) else { return false }
        if newText == sent { newText = "" }
        return true
    }

    /// Never adds a line twice because an answer got lost: after a failure, the
    /// list decides whether it was saved.
    func add(_ text: String) async -> Bool {
        guard let api else { return false }
        let line = Self.oneSpaced(text)
        error = nil
        do {
            // Looks for the line and adds it as the same person.
            return try await api.asOneJob {
                if self.unconfirmed[line] != nil {
                    try await self.reload()
                    if try await self.isSavedAfterAll(line) { return true }
                }
                self.unconfirmed[line] = self.unconfirmed[line] ?? Set(self.list?.items.map(\.id) ?? [])
                self.put(try await api.addWishlistItem(text: Self.trim(text)))
                self.unconfirmed[line] = nil
                self.changesSaved += 1
                return true
            }
        } catch {
            await load(from: api)
            if (try? await isSavedAfterAll(line)) == true { return true }
            self.error = error.localizedDescription
            return false
        }
    }

    func edit(_ item: WishlistItem, text: String) async -> Bool {
        if Self.trim(text) == item.text { return true }
        return await attempt { api in
            let saved = try await api.updateWishlistItem(id: item.id, text: Self.trim(text))
            if self.list?.items.contains(where: { $0.id == saved.id }) == true { self.put(saved) }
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

    /// The server stores any run of spaces as one.
    private static func oneSpaced(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func show(_ response: WishlistResponse) {
        list = response.wishlist
        canCreate = response.canCreate
        loadError = nil
    }

    /// A list that was on its way while a change was saved may lack that change,
    /// so it is loaded again.
    private func reload() async throws {
        guard let api else { return }
        while true {
            let before = changesSaved
            let response = try await api.getWishlist()
            if changesSaved == before { return show(response) }
        }
    }

    /// By id: a reload may have shown this line already.
    private func put(_ item: WishlistItem) {
        if let index = list?.items.firstIndex(where: { $0.id == item.id }) {
            list?.items[index] = item
        } else {
            list?.items.append(item)
        }
    }

    /// Whether the list has a new line of this person with the text of a failed add.
    private func isSavedAfterAll(_ line: String) async throws -> Bool {
        guard let api, let known = unconfirmed[line], let list else { return false }
        var candidates = list.items.filter {
            $0.canEdit && !known.contains($0.id) && Self.oneSpaced($0.text) == line
        }
        // Only an admin may edit other people's lines too; then the name decides,
        // as the server shows it. The app may not know the display name yet.
        if list.canManage && !candidates.isEmpty {
            let profile = try await api.getProfile()
            let displayName = Self.trim(profile.displayName ?? "")
            let name = displayName.isEmpty ? profile.username : displayName
            candidates.removeAll { $0.addedBy != name }
        }
        if candidates.isEmpty { return false }
        unconfirmed[line] = nil
        return true
    }

    private func attempt(_ change: (SapphoAPI) async throws -> Void) async -> Bool {
        guard let api else { return false }
        error = nil
        do {
            try await change(api)
            changesSaved += 1
            return true
        } catch {
            await load(from: api)
            self.error = error.localizedDescription
            return false
        }
    }
}
