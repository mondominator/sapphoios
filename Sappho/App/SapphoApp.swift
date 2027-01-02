import SwiftUI

@main
struct SapphoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var authRepository: AuthRepository
    @State private var api: SapphoAPI
    @State private var audioPlayer: AudioPlayerService
    @State private var phoneNotifications: PhoneNotifications

    init() {
        // UIDevice is main-thread API; capture the name once for the
        // X-Device-Name header that every request carries.
        ClientInfo.captureDeviceName()

        let repo = AuthRepository()
        let apiInstance = SapphoAPI(authRepository: repo)
        let playerInstance = AudioPlayerService()
        _authRepository = State(initialValue: repo)
        _api = State(initialValue: apiInstance)
        _audioPlayer = State(initialValue: playerInstance)
        let phoneNotificationsInstance = PhoneNotifications(api: apiInstance, authRepository: repo)
        _phoneNotifications = State(initialValue: phoneNotificationsInstance)

        // Configure the player's API reference eagerly so it's ready
        // before any caller (including CarPlay's didConnect, which can
        // fire before the SwiftUI view appears) tries to stream audio.
        // Previously this lived in the view's .task modifier, which
        // only runs when the SwiftUI view renders its first frame —
        // if the phone screen is off and CarPlay is the only active
        // scene, .task never fires and playBook() silently fails
        // because audioPlayer.api is nil.
        #if DEBUG
        UITestLaunch.apply(authRepository: repo, audioPlayer: playerInstance)
        WrapFixture.apply(authRepository: repo)
        #endif

        playerInstance.configure(api: apiInstance)
        DownloadManager.shared.configure(api: apiInstance)

        // Populate ServiceLocator so non-SwiftUI classes (e.g. CarPlaySceneDelegate) can access services
        ServiceLocator.shared.configure(
            api: apiInstance,
            audioPlayer: playerInstance,
            authRepository: repo,
            phoneNotifications: phoneNotificationsInstance
        )

        // Start reachability monitoring at launch so the Home screen already
        // knows the connection state before it decides whether to load the feed.
        _ = NetworkMonitor.shared
    }

    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(authRepository)
                .environment(audioPlayer)
                .environment(phoneNotifications)
                .environment(\.sapphoAPI, api)
                .preferredColorScheme(.dark)
                .task {
                    // configure(api:) already ran in init() so CarPlay
                    // has access from the start. Only restoreLastPlayed
                    // needs to be async and tied to the view lifecycle.
                    if authRepository.isAuthenticated {
                        await audioPlayer.restoreLastPlayed()
                    }
                    // Drop broken or outdated downloads (error bodies saved
                    // by older builds, partial files, files the server has
                    // since replaced or merged).
                    await DownloadManager.shared.auditDownloads(
                        online: authRepository.isAuthenticated && NetworkMonitor.shared.isConnected
                    )
                }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                audioPlayer.handleAppDidBecomeActive()
                DownloadManager.shared.continueBrokenOff()
                Task { await phoneNotifications.appOpened() }
            } else if newPhase == .background {
                phoneNotifications.scheduleNextCheck()
            }
        }
    }
}

// Environment key for SapphoAPI
private struct SapphoAPIKey: EnvironmentKey {
    static let defaultValue: SapphoAPI? = nil
}

extension EnvironmentValues {
    var sapphoAPI: SapphoAPI? {
        get { self[SapphoAPIKey.self] }
        set { self[SapphoAPIKey.self] = newValue }
    }
}
