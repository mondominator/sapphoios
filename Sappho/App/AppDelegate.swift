import BackgroundTasks
import Intents
import UIKit
import UserNotifications

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Audio session is configured by AudioPlayerService.setupAudioSession()
        // which sets .playback category with .longFormAudio policy.

        // Siri ("play <book> on Sappho", on the phone or in the car) needs the
        // user's permission once; asked on the phone, since CarPlay can't.
        if INPreferences.siriAuthorizationStatus() == .notDetermined {
            INPreferences.requestSiriAuthorization { _ in }
        }

        // Both must be in place before the app has finished launching: iOS may
        // have started it for a check, or for a tap on a notification.
        UNUserNotificationCenter.current().delegate = self
        BGTaskScheduler.shared.register(forTaskWithIdentifier: PhoneNotifications.taskIdentifier, using: .main) { task in
            MainActor.assumeIsolated { Self.runNotificationCheck(task) }
        }
        return true
    }

    @MainActor
    private static func runNotificationCheck(_ task: BGTask) {
        guard let phoneNotifications = ServiceLocator.shared.phoneNotifications else {
            task.setTaskCompleted(success: false)
            return
        }
        phoneNotifications.scheduleNextCheck()
        let work = Task {
            await phoneNotifications.check()
            if !Task.isCancelled { task.setTaskCompleted(success: true) }
        }
        // Out of time: the request is dropped and the check ends. A token that
        // is being renewed gets there on its own, see SapphoAPI.
        task.expirationHandler = {
            work.cancel()
            task.setTaskCompleted(success: false)
        }
    }

    // MARK: - Siri

    /// Siri asks the app itself (no Intents extension) to resolve "play X".
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        intent is INPlayMediaIntent ? PlayMediaIntentHandler.shared : nil
    }

    /// The resolved book, handed back in-app: start it the way a CarPlay tap
    /// does (immediately, from what the device has; the server copy after).
    func application(
        _ application: UIApplication,
        handle intent: INIntent,
        completionHandler: @escaping (INIntentResponse) -> Void
    ) {
        guard let intent = intent as? INPlayMediaIntent else {
            completionHandler(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
            return
        }
        Task { @MainActor in
            guard let book = await PlayMediaIntentHandler.shared.book(for: intent),
                  let player = ServiceLocator.shared.audioPlayer else {
                completionHandler(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
                return
            }
            CarPlayPlaybackStarter.start(
                book,
                downloaded: DownloadManager.shared.cachedMeta[book.id]?.toAudiobook(),
                player: player,
                showNowPlaying: {}
            )
            completionHandler(INPlayMediaIntentResponse(code: .success, userActivity: nil))
        }
    }

    // Handle background URL session events for downloads
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == DownloadManager.sessionIdentifier else {
            completionHandler()
            return
        }
        // iOS relaunched us to deliver finished transfers. Store the handler,
        // then make sure the background session (and its delegate) exists, or
        // the events are never delivered and the handler never called.
        DownloadManager.shared.backgroundCompletionHandler = completionHandler
        DownloadManager.shared.reattachSession()
    }
}

// MARK: - Notifications

extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let userInfo = response.notification.request.content.userInfo
        await MainActor.run { ServiceLocator.shared.phoneNotifications?.tapped(userInfo) }
    }

    /// The app was opened just as one arrived.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
