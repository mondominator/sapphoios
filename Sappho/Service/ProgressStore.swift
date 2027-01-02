import Foundation

/// Positions saved on this device, and progress updates waiting to be sent,
/// both scoped to one account (server + user).
///
/// Scoping matters: the offline queue used to be one global dictionary keyed
/// by book id, so a sync that failed during logout was replayed into whichever
/// account logged in next -- user A's position posted into user B's library,
/// or into a different server where that id is another book entirely.
final class ProgressStore {
    private let defaults: UserDefaults

    private static let localKey = "localProgressByAccount"
    private static let pendingKey = "pendingProgressByAccount"
    private static let serverKey = "serverPlaceByAccount"
    /// The old, unscoped queue: `[bookId: position]`.
    static let legacyPendingKey = "pendingProgressSync"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for key in [Self.localKey, Self.pendingKey, Self.serverKey] { renameAccounts(in: key) }
    }

    private func renameAccounts(in key: String) {
        let table = read(key)
        guard table.keys.contains(where: { AccountKey.normalized($0) != $0 }) else { return }
        write(Table(table.map { (AccountKey.normalized($0), $1) }) { one, other in
            one.merging(other) { $0.updatedAt > $1.updatedAt ? $0 : $1 }
        }, key)
    }

    // MARK: Local positions

    func localProgress(account: String, audiobookId: Int) -> LocalProgress? {
        guard let entry = localTable[account]?[String(audiobookId)] else { return nil }
        return LocalProgress(position: entry.position, updatedAt: Date(timeIntervalSince1970: entry.updatedAt))
    }

    func saveLocal(account: String, audiobookId: Int, position: Int, at date: Date = Date()) {
        var table = localTable
        table[account, default: [:]][String(audiobookId)] = Entry(position: position, updatedAt: date.timeIntervalSince1970, isCompared: true)
        localTable = table
    }

    // MARK: What the server has

    /// The place the server was last known to have; 0 for none.
    func knownServerPlace(account: String, audiobookId: Int) -> Int? {
        serverTable[account]?[String(audiobookId)]?.position
    }

    func serverHas(_ position: Int, account: String, audiobookId: Int) {
        setServerPlace(position, account: account, audiobookId: audiobookId)
    }

    /// nil: not known.
    func setServerPlace(_ position: Int?, account: String, audiobookId: Int) {
        var table = serverTable
        table[account, default: [:]][String(audiobookId)] = position.map {
            Entry(position: $0, updatedAt: Date().timeIntervalSince1970)
        }
        serverTable = table
    }

    /// Whether this device has a place that the server was not told about.
    func isUnsent(account: String, audiobookId: Int) -> Bool {
        let id = String(audiobookId)
        if let waiting = pendingTable[account]?[id] { return waiting.isTail != true }
        // Older versions queued what they could not send, and nothing else.
        guard let local = localTable[account]?[id], local.isCompared == true else { return false }
        guard let known = serverTable[account]?[id] else { return true }
        return !PlacePolicy.isSame(local.position, known.position)
    }

    /// For a start after the app was killed while playing: a place the server
    /// was not told about waits in the queue from now on. That is only the last
    /// bit of listening, so it gives way to whatever happened elsewhere since.
    func queueUnsent(account: String) {
        for (id, local) in localTable[account] ?? [:] {
            guard let id = Int(id), local.position >= PlacePolicy.firstSavedPlace, pending(account: account)[id] == nil,
                  isUnsent(account: account, audiobookId: id) else { continue }
            var table = pendingTable
            table[account, default: [:]][String(id)] = Entry(
                position: local.position, updatedAt: local.updatedAt,
                // Without a known place there is nothing to compare with.
                isTail: knownServerPlace(account: account, audiobookId: id) != nil
            )
            pendingTable = table
        }
    }

    // MARK: Pending (offline) queue

    func pending(account: String) -> [Int: Int] {
        var result: [Int: Int] = [:]
        for (id, entry) in pendingTable[account] ?? [:] {
            if let bookId = Int(id) { result[bookId] = entry.position }
        }
        return result
    }

    /// When a book was finished, if the server has not been told yet.
    func pendingFinish(account: String, audiobookId: Int) -> Date? {
        pendingTable[account]?[String(audiobookId)]?.finishedAt.map(Date.init(timeIntervalSince1970:))
    }

    /// The book was heard to its end, or marked finished at `place`. Takes the
    /// place of a waiting position.
    func savePendingFinish(account: String, audiobookId: Int, place: Int? = nil, at date: Date = Date()) {
        var table = pendingTable
        let time = date.timeIntervalSince1970
        table[account, default: [:]][String(audiobookId)] = Entry(position: 0, updatedAt: time, finishedAt: time, finishedPlace: place)
        pendingTable = table
    }

    /// The place a book was marked finished at, if the server has not been told yet.
    func pendingFinishPlace(account: String, audiobookId: Int) -> Int? {
        pendingTable[account]?[String(audiobookId)]?.finishedPlace
    }

    /// The book was cleared, or is not finished after all, if the server has
    /// not been told yet.
    func pendingReset(account: String, audiobookId: Int) -> PendingReset? {
        guard let entry = pendingTable[account]?[String(audiobookId)], let kind = entry.reset else { return nil }
        return PendingReset(kind: kind, askedAt: Date(timeIntervalSince1970: entry.resetAt ?? entry.updatedAt), ours: entry.resetPlaces ?? [])
    }

    /// Takes the place of everything that waits. `position` was heard since; 0 for nothing.
    func savePendingReset(_ reset: PendingReset, account: String, audiobookId: Int, position: Int = 0) {
        var table = pendingTable
        let time = reset.askedAt.timeIntervalSince1970
        table[account, default: [:]][String(audiobookId)] = Entry(position: position, updatedAt: time, reset: reset.kind, resetAt: time, resetPlaces: reset.ours)
        pendingTable = table
    }

    /// The place the server has as far as anybody here knows: what it was known
    /// to have, or what it `showed` since.
    func newestServerPlace(account: String, audiobookId: Int, showed progress: Progress?) -> Int? {
        guard let known = serverTable[account]?[String(audiobookId)] else { return progress?.position }
        guard let progress, let date = ProgressReconciler.parseServerTimestamp(progress.updatedAt),
              date.timeIntervalSince1970 > known.updatedAt else { return known.position }
        return progress.position
    }

    func savePending(account: String, audiobookId: Int, position: Int, at date: Date = Date()) {
        var table = pendingTable
        // Listening again does not undo a finish or a reset that still waits.
        let waiting = table[account]?[String(audiobookId)]
        table[account, default: [:]][String(audiobookId)] = Entry(
            position: position, updatedAt: date.timeIntervalSince1970,
            finishedAt: waiting?.finishedAt, finishedPlace: waiting?.finishedPlace,
            reset: waiting?.reset, resetAt: waiting?.resetAt, resetPlaces: waiting?.resetPlaces
        )
        pendingTable = table
    }

    func removePending(account: String, audiobookId: Int) {
        var table = pendingTable
        table[account]?.removeValue(forKey: String(audiobookId))
        if table[account]?.isEmpty == true { table.removeValue(forKey: account) }
        pendingTable = table
    }

    /// Forget everything queued and saved for an account (logout).
    func clear(account: String) {
        var pending = pendingTable
        pending.removeValue(forKey: account)
        pendingTable = pending
        var local = localTable
        local.removeValue(forKey: account)
        localTable = local
        var server = serverTable
        server.removeValue(forKey: account)
        serverTable = server
    }

    /// The pre-scoping queue has no owner recorded. Attribute it to the account
    /// that is signed in now (the only plausible owner, since it was written by
    /// this install), or drop it when nobody is. The server's forward-only
    /// replay guard bounds the damage either way.
    func migrateLegacyPending(to account: String?) {
        guard let legacy = defaults.dictionary(forKey: Self.legacyPendingKey) as? [String: Int] else { return }
        defaults.removeObject(forKey: Self.legacyPendingKey)
        guard let account else { return }
        for (id, position) in legacy {
            if let bookId = Int(id) { savePending(account: account, audiobookId: bookId, position: position) }
        }
    }

    // MARK: Storage

    private struct Entry: Codable {
        let position: Int
        let updatedAt: TimeInterval
        /// Only in the queue, and missing in what older versions saved.
        var finishedAt: TimeInterval?
        var finishedPlace: Int?
        /// Only for local places: saved by a version that knows the server's.
        var isCompared: Bool?
        /// Only in the queue, see `queueUnsent`.
        var isTail: Bool?
        /// Only in the queue, see `savePendingReset`.
        var reset: PendingReset.Kind?
        var resetAt: TimeInterval?
        var resetPlaces: [Int]?
    }

    private typealias Table = [String: [String: Entry]]

    private var localTable: Table {
        get { read(Self.localKey) }
        set { write(newValue, Self.localKey) }
    }

    private var pendingTable: Table {
        get { read(Self.pendingKey) }
        set { write(newValue, Self.pendingKey) }
    }

    private var serverTable: Table {
        get { read(Self.serverKey) }
        set { write(newValue, Self.serverKey) }
    }

    private func read(_ key: String) -> Table {
        guard let data = defaults.data(forKey: key),
              let table = try? JSONDecoder().decode(Table.self, from: data) else { return [:] }
        return table
    }

    private func write(_ table: Table, _ key: String) {
        if let data = try? JSONEncoder().encode(table) {
            defaults.set(data, forKey: key)
        }
    }
}
