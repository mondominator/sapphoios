import BackgroundTasks
import Foundation
import UIKit
import UserNotifications

/// A tap on a notification of the phone. Without a target it opens the bell.
struct NotificationTap: Equatable {
    var itemId: Int?
    var target: NotificationTarget?
}

/// The parts of iOS that `PhoneNotifications` needs; tests have their own.
@MainActor
protocol PhoneNotificationSystem {
    func isAllowed() async -> Bool
    /// The person was never asked on this phone.
    func isUndecided() async -> Bool
    /// Asks the person the first time; afterwards iOS answers by itself.
    func requestPermission() async -> Bool
    func show(id: String, title: String, body: String, userInfo: [String: Any]) async
    /// What is on the lock screen or in Notification Center: id and user info.
    func shown() async -> [(id: String, userInfo: [AnyHashable: Any])]
    func remove(_ ids: [String])
    func removeAll()
    func scheduleCheck()
    func cancelCheck()
}

/// "Notifications on this phone": while it is on, iOS wakes the app now and
/// then, it asks the person's own server what is new in the bell, and that
/// shows as a notification of the phone. Nothing else is involved: no push
/// service. iOS decides when, so they may be late.
///
/// It is turned on for one account. What is kept is that account and the
/// newest notification it has seen; what is on the screen is asked from iOS.
@MainActor
@Observable
final class PhoneNotifications {
    /// Also in Info.plist.
    nonisolated static let taskIdentifier = "com.sappho.audiobook.notifications"
    /// The earliest; iOS usually takes longer.
    nonisolated static let interval: TimeInterval = 15 * 60

    private static let accountKey = "phoneNotifications.account"
    private static let lastIdKey = "phoneNotifications.lastId"
    private static let idsKey = "ids"
    private static let typeKey = "type"
    private static let metadataKey = "metadata"

    private let api: SapphoAPI
    private let authRepository: AuthRepository
    private let system: PhoneNotificationSystem
    private let defaults: UserDefaults

    /// Turned on for this account; the others have it off.
    private var account: String? {
        didSet { defaults.set(account, forKey: Self.accountKey) }
    }
    /// Nil until the first check, which only notes where to start.
    private var lastId: Int? {
        didSet { defaults.set(lastId, forKey: Self.lastIdKey) }
    }

    private(set) var tap: NotificationTap?

    var isOn: Bool {
        account != nil && account == authRepository.accountKey
    }

    init(api: SapphoAPI, authRepository: AuthRepository, system: PhoneNotificationSystem? = nil, defaults: UserDefaults = .standard) {
        self.api = api
        self.authRepository = authRepository
        self.system = system ?? DevicePhoneNotificationSystem()
        self.defaults = defaults
        account = defaults.string(forKey: Self.accountKey).map(AccountKey.normalized)
        lastId = defaults.object(forKey: Self.lastIdKey) as? Int
    }

    // MARK: - The switch

    func isAllowed() async -> Bool {
        await system.isAllowed()
    }

    /// False when the phone does not let the app show notifications.
    func turnOn() async -> Bool {
        guard await system.requestPermission() else { return false }
        guard let current = authRepository.accountKey, authRepository.isAuthenticated else { return true }
        lastId = nil
        account = current
        await check()
        return true
    }

    /// Also at sign-out: nothing of the account is left on the phone.
    func turnOff() {
        account = nil
        lastId = nil
        pause()
    }

    /// Signed in, out, or as somebody else. An expired sign-in only pauses it.
    func accountChanged() {
        if account != nil, account != authRepository.accountKey {
            turnOff()
        } else if !authRepository.isAuthenticated {
            pause()
        }
    }

    private func pause() {
        system.cancelCheck()
        system.removeAll()
        tap = nil
    }

    /// A new phone restored from a backup has the switch on, but was never
    /// asked for the permission.
    func appOpened() async {
        if isOn, await system.isUndecided() { _ = await system.requestPermission() }
    }

    // MARK: - Checking

    /// The app went to the background, or a check begins.
    func scheduleNextCheck() {
        if isOn, authRepository.isAuthenticated { system.scheduleCheck() }
    }

    /// One small request, and at most one notification.
    func check() async {
        // The whole check stays with the account it started with.
        guard isOn, let current = account, authRepository.isAuthenticated, await system.isAllowed() else { return }
        let seenBefore = lastId
        let items: [NotificationItem]
        do {
            items = try await api.checkNotifications(limit: NotificationDigest.limit, account: current)
        } catch APIError.httpError(statusCode: 401, _, _) {
            // The person has to sign in again. The app says so when it is
            // opened, and checks go on after that.
            if account == current, isOn { system.cancelCheck() }
            return
        } catch {
            return // Out of reach or restarting: the next check is soon enough.
        }
        // Signed out, turned off or another account while the server answered.
        guard isOn, account == current, authRepository.isAuthenticated else { return }

        let digest = lastId.flatMap { NotificationDigest(items, since: $0) }
        // All of them older than what was known before asking: the server was
        // restored from a backup, and counts on from there.
        let newest = items.map(\.id).max() ?? 0
        if let seenBefore, newest < seenBefore, lastId == seenBefore { lastId = newest }
        await bellSeen(items, limit: NotificationDigest.limit)
        guard let digest, isOn, account == current else { return }

        var userInfo: [String: Any] = [Self.idsKey: digest.ids]
        if digest.ids.count == 1, let item = items.first(where: { $0.id == digest.ids[0] }) {
            userInfo[Self.typeKey] = item.type
            userInfo[Self.metadataKey] = item.metadata
        }
        let id = String(digest.ids[0])
        await system.show(id: id, title: digest.title, body: digest.lines.joined(separator: "\n"), userInfo: userInfo)
        if !isOn || account != current || !authRepository.isAuthenticated { system.remove([id]) }
    }

    /// The newest `limit` notifications of the bell are known. What has been
    /// read leaves the screen, and none of these comes up (again).
    func bellSeen(_ items: [NotificationItem], limit: Int) async {
        guard isOn else { return }
        lastId = max(items.map(\.id).max() ?? 0, lastId ?? 0)
        await remove { NotificationDigest.isDone($0, items: items, limit: limit) }
    }

    /// One notification of the bell was read, in the app or by a tap.
    func read(_ id: Int) async {
        await remove { $0 == [id] }
    }

    /// Nothing in the bell is unread.
    func allRead() {
        system.removeAll()
    }

    private func remove(where done: ([Int]) -> Bool) async {
        let ids = await system.shown().filter { done($0.userInfo[Self.idsKey] as? [Int] ?? []) }.map(\.id)
        if !ids.isEmpty { system.remove(ids) }
    }

    // MARK: - Taps

    func tapped(_ userInfo: [AnyHashable: Any]) {
        let ids = userInfo[Self.idsKey] as? [Int] ?? []
        tap = NotificationTap(
            itemId: ids.count == 1 ? ids[0] : nil,
            target: (userInfo[Self.typeKey] as? String).flatMap {
                NotificationTarget(type: $0, metadata: userInfo[Self.metadataKey] as? String)
            }
        )
    }

    func tapHandled() {
        tap = nil
    }
}

/// iOS itself.
@MainActor
final class DevicePhoneNotificationSystem: PhoneNotificationSystem {
    private let center = UNUserNotificationCenter.current()

    func isAllowed() async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional || status == .ephemeral
    }

    func isUndecided() async -> Bool {
        await center.notificationSettings().authorizationStatus == .notDetermined
    }

    func requestPermission() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func show(id: String, title: String, body: String, userInfo: [String: Any]) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = "bell"
        content.userInfo = userInfo
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func shown() async -> [(id: String, userInfo: [AnyHashable: Any])] {
        await center.deliveredNotifications().map { ($0.request.identifier, $0.request.content.userInfo) }
    }

    func remove(_ ids: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    func removeAll() {
        center.removeAllDeliveredNotifications()
    }

    func scheduleCheck() {
        let request = BGAppRefreshTaskRequest(identifier: PhoneNotifications.taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: PhoneNotifications.interval)
        // Refused where Background App Refresh is off, and in the simulator.
        try? BGTaskScheduler.shared.submit(request)
    }

    func cancelCheck() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: PhoneNotifications.taskIdentifier)
    }
}
