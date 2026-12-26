import SwiftUI

/// "Notifications on this phone" in Settings. iOS asks for permission when it
/// is turned on, not before.
struct PhoneNotificationsSection: View {
    @Environment(PhoneNotifications.self) private var phoneNotifications
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @State private var isAllowed = true
    @State private var wasRefused = false
    @State private var isTurningOn = false

    private var isBlocked: Bool {
        !isAllowed && (phoneNotifications.isOn || wasRefused)
    }

    var body: some View {
        Section {
            Toggle("Notifications on This Phone", isOn: Binding(
                get: { phoneNotifications.isOn || isTurningOn },
                set: { $0 ? turnOn() : turnOff() }
            ))
            if isBlocked {
                Text("This phone does not let Sappho show notifications. Allow them in Settings\(phoneNotifications.isOn ? "." : ", then turn this on.")")
                    .font(.subheadline)
                    .foregroundColor(.sapphoWarning)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text("Shows what is new in the bell. iOS decides when Sappho may ask your server, so they may arrive later, sometimes by hours. They stop while Sappho is closed in the app switcher.")
        }
        // Back from the phone's settings.
        .task(id: scenePhase) {
            isAllowed = await phoneNotifications.isAllowed()
        }
    }

    private func turnOn() {
        guard !isTurningOn else { return }
        isTurningOn = true
        Task {
            isAllowed = await phoneNotifications.turnOn()
            wasRefused = !isAllowed
            isTurningOn = false
        }
    }

    private func turnOff() {
        wasRefused = false
        phoneNotifications.turnOff()
    }
}
