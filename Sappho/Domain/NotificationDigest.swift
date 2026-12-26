import Foundation

/// What one check of the bell means for the phone.
struct NotificationDigest: Equatable {
    let title: String
    /// Newest first; one line per notification of the bell.
    let lines: [String]
    /// The notifications of the bell this one stands for.
    let ids: [Int]
    /// Where a tap leads. Nil opens the bell.
    let target: NotificationTarget?

    /// How many notifications one check asks for.
    static let limit = 20
    private static let maxLines = 4

    /// Nil when there is nothing new and unread since `lastSeen`.
    init?(_ items: [NotificationItem], since lastSeen: Int) {
        let new = items.filter { $0.id > lastSeen && $0.isUnread }.sorted { $0.id > $1.id }
        guard let newest = new.first else { return nil }
        if new.count == 1 {
            title = newest.title
            target = newest.target
        } else {
            title = "\(new.count)\(new.count >= Self.limit ? "+" : "") new notifications"
            target = nil
        }
        lines = new.prefix(Self.maxLines).map(\.message)
        ids = new.map(\.id)
    }

    /// True when nothing of `shown` is left to read. `items` are the newest of
    /// the bell; one that is older than all of them is unknown.
    static func isDone(_ shown: [Int], items: [NotificationItem], limit: Int) -> Bool {
        let oldest = items.count < limit ? 0 : items.map(\.id).min() ?? 0
        return !shown.contains { id in
            guard let item = items.first(where: { $0.id == id }) else { return id < oldest }
            return item.isUnread
        }
    }
}
