import Foundation
import Security
import os

enum AccountKey {
    /// The same for every spelling of an address ("https://Books.example:443/").
    /// Also for keys that older versions saved as they were typed.
    static func normalized(_ key: String) -> String {
        guard let end = key.lastIndex(of: "|"), var address = URLComponents(string: String(key[..<end])) else { return key }
        address.scheme = address.scheme?.lowercased()
        address.host = address.host?.lowercased()
        if address.port == (address.scheme == "https" ? 443 : 80) { address.port = nil }
        while address.path.hasSuffix("/") { address.path.removeLast() }
        return (address.string ?? String(key[..<end])) + key[end...]
    }
}

@Observable
class AuthRepository {
    private let keychain = KeychainService()
    private let defaults = UserDefaults.standard

    // UserDefaults keys (survives Keychain corruption)
    private let kServerURL = "sappho_serverURL"
    private let kCurrentUser = "sappho_currentUser"
    private let kCurrentLoginUser = "sappho_currentLoginUser"
    private let kMigrated = "sappho_migratedToSplitStorage"
    private let kMustChangePassword = "sappho_mustChangePassword"

    private(set) var serverURL: URL?
    private(set) var token: String?
    private(set) var refreshToken: String?
    private(set) var currentUser: User?
    private(set) var currentLoginUser: LoginUser?
    /// The server requires a new password before anything else works (it
    /// answers 403 `must_change_password` to every other route). Persisted so
    /// a relaunch still shows the change-password screen.
    private(set) var mustChangePassword: Bool = false
    /// One-off message for the login screen (e.g. after a password change
    /// signs the user out). Not persisted.
    var loginNotice: String?

    var isAuthenticated: Bool {
        token != nil && serverURL != nil
    }

    /// Identifies the signed-in account (server + user id). Used to scope data
    /// that must never leak into another account, such as queued progress.
    var accountKey: String? {
        guard let serverURL, let userId = currentLoginUser?.id ?? currentUser?.id else { return nil }
        return AccountKey.normalized("\(serverURL.absoluteString)|\(userId)")
    }

    /// One sign-in as it was at one moment: values that belong together.
    struct Session {
        let serverURL: URL
        let token: String
        let refreshToken: String?
        let accountKey: String?

        /// The same person on the same server; the tokens may have been renewed.
        func isSameSignIn(as other: Session) -> Bool {
            serverURL == other.serverURL && accountKey == other.accountKey
        }
    }

    /// Read on the main thread, where sign-in and sign-out write.
    @MainActor
    var session: Session? {
        guard let serverURL, let token else { return nil }
        return Session(serverURL: serverURL, token: token, refreshToken: refreshToken, accountKey: accountKey)
    }

    /// Called on the main thread right after somebody signed in or out, or the
    /// sign-in expired. Not for renewed tokens.
    @ObservationIgnored private var signInListeners: [UUID: () -> Void] = [:]

    func addSignInListener(_ listener: @escaping () -> Void) -> UUID {
        let id = UUID()
        signInListeners[id] = listener
        return id
    }

    func removeSignInListener(_ id: UUID) {
        signInListeners[id] = nil
    }

    private func signInChanged() {
        for listener in signInListeners.values { listener() }
    }

    var isAdmin: Bool {
        currentUser?.isAdminUser ?? currentLoginUser?.isAdminUser ?? false
    }

    init() {
        migrateIfNeeded()
        loadStoredCredentials()
    }

    /// One-time migration: move server URL and user info from Keychain to UserDefaults.
    /// Token stays in Keychain (secure). Everything else moves to UserDefaults (resilient).
    private func migrateIfNeeded() {
        guard !defaults.bool(forKey: kMigrated) else { return }

        // Migrate server URL
        if let urlString = keychain.get("serverURL") {
            defaults.set(urlString, forKey: kServerURL)
            keychain.delete("serverURL")
        }

        // Migrate user data
        if let userData = keychain.getData("currentUser") {
            defaults.set(userData, forKey: kCurrentUser)
            keychain.delete("currentUser")
        }

        if let loginUserData = keychain.getData("currentLoginUser") {
            defaults.set(loginUserData, forKey: kCurrentLoginUser)
            keychain.delete("currentLoginUser")
        }

        defaults.set(true, forKey: kMigrated)
    }

    private func loadStoredCredentials() {
        // Server URL from UserDefaults (resilient)
        if let urlString = defaults.string(forKey: kServerURL), let url = URL(string: urlString) {
            serverURL = url
        }

        // Tokens from Keychain (secure)
        token = keychain.get("authToken")
        refreshToken = keychain.get("refreshToken")

        // User info from UserDefaults (resilient)
        if let userData = defaults.data(forKey: kCurrentUser) {
            currentUser = try? JSONDecoder().decode(User.self, from: userData)
        }
        if let loginUserData = defaults.data(forKey: kCurrentLoginUser) {
            currentLoginUser = try? JSONDecoder().decode(LoginUser.self, from: loginUserData)
        }
        mustChangePassword = defaults.bool(forKey: kMustChangePassword)
    }

    func store(serverURL: URL, token: String, refreshToken: String?, user: LoginUser, mustChangePassword: Bool = false) {
        self.serverURL = serverURL
        self.token = token
        self.refreshToken = refreshToken
        self.currentLoginUser = user
        self.currentUser = nil
        setMustChangePassword(mustChangePassword)

        // Tokens in Keychain (secure)
        keychain.set(token, forKey: "authToken")
        if let refreshToken {
            keychain.set(refreshToken, forKey: "refreshToken")
        } else {
            keychain.delete("refreshToken")
        }

        // Everything else in UserDefaults (survives Keychain issues)
        defaults.set(serverURL.absoluteString, forKey: kServerURL)
        if let userData = try? JSONEncoder().encode(user) {
            defaults.set(userData, forKey: kCurrentLoginUser)
        }
        signInChanged()
    }

    /// Replace just the access + refresh tokens after a successful refresh.
    /// Refresh tokens rotate, so both are overwritten. Server URL and user
    /// info are left untouched.
    func updateTokens(token: String, refreshToken: String) {
        self.token = token
        self.refreshToken = refreshToken
        if !keychain.set(token, forKey: "authToken") {
            KeychainService.logger.error("Failed to persist rotated auth token to Keychain")
        }
        if !keychain.set(refreshToken, forKey: "refreshToken") {
            // Losing the rotated refresh token is fatal for the session: the old
            // refresh token was already consumed server-side, so the next refresh
            // attempt will trip the backend's reuse detection and revoke the
            // whole token family, forcing a re-login.
            KeychainService.logger.fault("CRITICAL: failed to persist rotated refresh token to Keychain — session will not survive token expiry")
        }
    }

    func updateUser(_ user: User) {
        self.currentUser = user
        if let userData = try? JSONEncoder().encode(user) {
            defaults.set(userData, forKey: kCurrentUser)
        }
    }

    #if DEBUG
    /// UI tests only: a session held in memory, never written to the
    /// Keychain or UserDefaults.
    func useInMemorySession(serverURL: URL, token: String) {
        self.serverURL = serverURL
        self.token = token
        self.mustChangePassword = false
    }
    #endif

    func setMustChangePassword(_ value: Bool) {
        mustChangePassword = value
        defaults.set(value, forKey: kMustChangePassword)
    }

    /// Clear only the auth token (called on 401 — session expired).
    /// Preserves server URL and user info so the login screen can
    /// pre-fill them instead of making the user re-enter everything.
    func clearToken() {
        token = nil
        refreshToken = nil
        keychain.delete("authToken")
        keychain.delete("refreshToken")
        signInChanged()
    }

    /// Full logout — wipes everything. Called when the user explicitly
    /// logs out from the settings screen.
    func clear() {
        serverURL = nil
        token = nil
        refreshToken = nil
        currentUser = nil
        currentLoginUser = nil
        mustChangePassword = false

        keychain.delete("authToken")
        keychain.delete("refreshToken")
        defaults.removeObject(forKey: kServerURL)
        defaults.removeObject(forKey: kCurrentUser)
        defaults.removeObject(forKey: kCurrentLoginUser)
        defaults.removeObject(forKey: kMustChangePassword)
        signInChanged()
    }
}

// MARK: - Keychain Service
class KeychainService {
    private let service = "com.sappho.audiobooks"

    /// Logs key names and OSStatus codes only — never token/data contents.
    static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.sappho.audiobooks",
        category: "Keychain"
    )

    @discardableResult
    func set(_ value: String, forKey key: String) -> Bool {
        guard let data = value.data(using: .utf8) else {
            Self.logger.error("Keychain set failed for key '\(key, privacy: .public)': value not UTF-8 encodable")
            return false
        }
        return setData(data, forKey: key)
    }

    @discardableResult
    func setData(_ data: Data, forKey key: String) -> Bool {
        // Delete existing item first
        delete(key)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            Self.logger.error("Keychain write failed for key '\(key, privacy: .public)': OSStatus \(status)")
            return false
        }
        return true
    }

    func get(_ key: String) -> String? {
        guard let data = getData(key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func getData(_ key: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess else {
            if status != errSecItemNotFound {
                Self.logger.error("Keychain read failed for key '\(key, privacy: .public)': OSStatus \(status)")
            }
            return nil
        }
        return result as? Data
    }

    @discardableResult
    func delete(_ key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]

        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            Self.logger.error("Keychain delete failed for key '\(key, privacy: .public)': OSStatus \(status)")
            return false
        }
        return true
    }
}
