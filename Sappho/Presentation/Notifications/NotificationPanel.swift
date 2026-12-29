import SwiftUI

struct NotificationPanel: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.sapphoAPI) private var api
    @Environment(\.dismiss) private var dismiss
    @Environment(PhoneNotifications.self) private var phoneNotifications

    private static let limit = 50

    @State private var notifications: [NotificationItem] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var onMarkedRead: () -> Void = {}
    /// Called after this sheet has begun to close.
    var onOpen: (NotificationTarget) -> Void = { _ in }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.sapphoBackground.ignoresSafeArea()

                if isLoading {
                    ProgressView()
                        .tint(.sapphoPrimary)
                        .accessibilityLabel("Loading")
                } else if let errorMessage {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.sapphoIconXLarge)
                            .foregroundColor(.sapphoTextMuted)
                            .accessibilityHidden(true)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundColor(.sapphoTextMuted)
                            .multilineTextAlignment(.center)
                        Button("Retry") {
                            Task { await loadNotifications() }
                        }
                        .foregroundColor(.sapphoPrimary)
                    }
                    .padding()
                    .announces(errorMessage)
                } else if notifications.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "bell.slash")
                            .font(.sapphoIconXLarge)
                            .foregroundColor(.sapphoTextMuted)
                            .accessibilityHidden(true)
                        Text("No notifications yet")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                            .foregroundColor(.white)
                        Text("You'll be notified when new audiobooks are added or other events occur.")
                            .font(.subheadline)
                            .foregroundColor(.sapphoTextMuted)
                            .multilineTextAlignment(.center)
                    }
                    .padding()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(notifications) { notification in
                                notificationRow(notification)
                                    .contentShape(Rectangle())
                                    .onTapGesture { tap(notification) }
                                    .spoken(as: SpokenText.join([
                                        notification.title,
                                        notification.message,
                                        spokenDate(from: notification.createdAt),
                                    ]))
                                    .accessibilityValue(notification.isUnread ? "Unread" : "")
                                    .accessibilityAddTraits(.isButton)
                                    .accessibilityAction { tap(notification) }

                                Divider()
                                    .background(Color.white.opacity(0.06))
                            }
                        }
                    }
                }
            }
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.sapphoSurface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                if typeSize > .large {
                    // The bar's own title would be cut off between the buttons.
                    ToolbarItem(placement: .principal) {
                        Text("Notifications")
                            .font(.headline)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") {
                        dismiss()
                    }
                    .foregroundColor(.sapphoPrimary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if notifications.contains(where: { $0.isUnread }) {
                        Button("Mark all read") {
                            Task { await markAllRead() }
                        }
                        .font(.subheadline)
                        .foregroundColor(.sapphoPrimary)
                    }
                }
            }
        }
        .task {
            await loadNotifications()
        }
    }

    // MARK: - Notification Row

    @ViewBuilder
    private func notificationRow(_ notification: NotificationItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            // Unread indicator
            Circle()
                .fill(notification.isUnread ? Color.sapphoPrimary : Color.clear)
                .frame(width: 8, height: 8)
                .padding(.top, 6)

            // Type icon
            Image(systemName: Self.icon(for: notification.type))
                .font(.sapphoIconTiny)
                .foregroundColor(Self.color(for: notification.type))
                .frame(width: 32, height: 32)
                .background(Self.color(for: notification.type).opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: 8))

            // Content
            VStack(alignment: .leading, spacing: 4) {
                Text(notification.title)
                    .font(.subheadline)
                    .fontWeight(notification.isUnread ? .semibold : .regular)
                    .foregroundColor(.white)
                    .adaptiveLineLimit(2)

                Text(notification.message)
                    .font(.caption)
                    .foregroundColor(.sapphoTextMuted)
                    .adaptiveLineLimit(3)

                Text(relativeDate(from: notification.createdAt))
                    .font(.caption2)
                    .foregroundColor(Color.sapphoTextMuted.faint(0.7))
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(notification.isUnread ? Color.sapphoPrimary.opacity(0.05) : Color.clear)
    }

    // MARK: - Helpers

    static func icon(for type: String) -> String {
        switch type {
        case "new_audiobook":
            return "book.fill"
        case "new_public_collection", "collection_item_added":
            return "folder.fill"
        case "new_review":
            return "star.fill"
        case NotificationTarget.wishlistAdded:
            return "checklist"
        case "system":
            return "gearshape.fill"
        default:
            return "bell.fill"
        }
    }

    static func color(for type: String) -> Color {
        switch type {
        case "new_audiobook":
            return .sapphoPrimary
        case "new_public_collection", "collection_item_added":
            return .orange
        case "new_review":
            return .yellow
        case NotificationTarget.wishlistAdded:
            return .sapphoPrimary
        case "system":
            return .sapphoTextMuted
        default:
            return .sapphoPrimary
        }
    }

    private func spokenDate(from dateString: String) -> String {
        guard let parsed = ProgressReconciler.parseServerTimestamp(dateString) else { return dateString }
        return SpokenText.ago(Date().timeIntervalSince(parsed)) ?? relativeDate(from: dateString)
    }

    private func relativeDate(from dateString: String) -> String {
        guard let parsed = ProgressReconciler.parseServerTimestamp(dateString) else { return dateString }

        let now = Date()
        let interval = now.timeIntervalSince(parsed)

        if interval < 60 {
            return "Just now"
        } else if interval < 3600 {
            let minutes = Int(interval / 60)
            return "\(minutes)m ago"
        } else if interval < 86400 {
            let hours = Int(interval / 3600)
            return "\(hours)h ago"
        } else if interval < 604800 {
            let days = Int(interval / 86400)
            return "\(days)d ago"
        } else {
            let dateFormatter = DateFormatter()
            dateFormatter.dateStyle = .medium
            dateFormatter.timeStyle = .none
            return dateFormatter.string(from: parsed)
        }
    }

    // MARK: - Actions

    private func tap(_ notification: NotificationItem) {
        Task { await markRead(notification) }
        guard let target = notification.target else { return }
        dismiss()
        onOpen(target)
    }

    private func loadNotifications() async {
        isLoading = true
        errorMessage = nil
        do {
            notifications = try await api?.getNotifications(limit: Self.limit) ?? []
            isLoading = false
            await phoneNotifications.bellSeen(notifications, limit: Self.limit)
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func markRead(_ notification: NotificationItem) async {
        guard notification.isUnread else { return }
        do {
            try await api?.markNotificationRead(id: notification.id)
            // Flip the local flag instead of re-fetching the whole list.
            if let index = notifications.firstIndex(where: { $0.id == notification.id }) {
                notifications[index].isRead = 1
            }
            onMarkedRead()
            await phoneNotifications.read(notification.id)
        } catch {
            // Silently fail - non-critical
        }
    }

    private func markAllRead() async {
        do {
            try await api?.markAllNotificationsRead()
            phoneNotifications.allRead()
            if let updated = try? await api?.getNotifications() {
                notifications = updated
            }
            onMarkedRead()
            VoiceOver.announce("All notifications marked as read")
        } catch {
            // Silently fail
        }
    }
}
