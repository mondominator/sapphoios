import Foundation

/// Holds this account's Wrap and whether the story is open. Shared by the
/// Home banner, the Profile row and MainView (which presents the story).
@MainActor
@Observable
final class WrapViewModel {
    static let shared = WrapViewModel()

    var wrap: Wrap?
    var isStoryPresented = false

    /// Bumped on dismissal so views re-read `showsBanner`.
    private(set) var dismissalVersion = 0
    private var loadedAccount: String?
    @ObservationIgnored private let dismissals: WrapDismissals

    init(defaults: UserDefaults = .standard) {
        dismissals = WrapDismissals(defaults: defaults)
    }

    /// Fetches the wrap. Any failure (an older server's 404, offline, a bad
    /// body) hides every entry point silently.
    func load(api: SapphoAPI) async {
        #if DEBUG
        if WrapFixture.isActive { return }
        #endif
        if loadedAccount != api.accountKey {
            wrap = nil
            loadedAccount = api.accountKey
        }
        do {
            wrap = try await api.fetchWrap(tz: TimeZone.current.identifier)
        } catch {
            wrap = nil
        }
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
