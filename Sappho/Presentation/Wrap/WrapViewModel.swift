import Foundation

/// Holds this account's Wrap and whether the story is open. Shared by the
/// Home banner, the Profile row and MainView (which presents the story).
///
/// A wrap belongs to one account: a response that comes back after the
/// account changed is dropped, and an account change (switch or logout)
/// clears the wrap and closes the story.
@MainActor
@Observable
final class WrapViewModel {
    static let shared = WrapViewModel()

    var wrap: Wrap?
    var isStoryPresented = false

    /// Bumped on dismissal so views re-read `showsBanner`.
    private(set) var dismissalVersion = 0
    @ObservationIgnored private var loadedAccount: String?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private let dismissals: WrapDismissals

    init(defaults: UserDefaults = .standard) {
        dismissals = WrapDismissals(defaults: defaults)
    }

    /// Fetches the wrap. Any failure (an older server's 404, offline, a bad
    /// body) hides every entry point silently. A newer load cancels an
    /// older one still in flight.
    func load(api: SapphoAPI) async {
        #if DEBUG
        if WrapFixture.isActive { return }
        #endif
        let account = api.accountKey
        accountChanged(to: account)
        guard account != nil else { return }

        loadTask?.cancel()
        let task = Task { [weak self] in
            let result = try? await api.fetchWrap(tz: TimeZone.current.identifier)
            // Drop the answer if a newer load replaced this one, or the
            // account changed while it was in flight.
            guard let self, !Task.isCancelled,
                  api.accountKey == account, self.loadedAccount == account else { return }
            self.wrap = result
        }
        loadTask = task
        await task.value
    }

    /// Call on every account change, logout included (nil). A different
    /// account clears the wrap, closes the story and cancels a pending load.
    func accountChanged(to accountKey: String?) {
        guard accountKey != loadedAccount else { return }
        loadTask?.cancel()
        loadTask = nil
        wrap = nil
        isStoryPresented = false
        loadedAccount = accountKey
    }

    func showsEntry(isAdmin: Bool) -> Bool {
        WrapPolicy.showsEntry(wrap, isAdmin: isAdmin)
    }

    func showsBanner(isAdmin: Bool) -> Bool {
        _ = dismissalVersion
        return WrapPolicy.showsBanner(wrap, isAdmin: isAdmin, dismissals: dismissals)
    }

    func dismissBanner() {
        guard let wrap else { return }
        dismissals.dismiss(year: wrap.year)
        dismissalVersion += 1
    }

    func openStory() {
        guard wrap != nil else { return }
        isStoryPresented = true
    }
}
