import SwiftUI

struct LoginView: View {
    @Environment(AuthRepository.self) private var authRepository
    @Environment(\.sapphoAPI) private var api

    @State private var serverURL: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?
    @State private var showPassword: Bool = false
    @FocusState private var isPasswordFocused: Bool
    /// Set while the server waits for the code of an account with two-step sign-in.
    @State private var mfaToken: String?
    @State private var code: String = ""
    @FocusState private var isCodeFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 32) {
                // Logo and Title
                VStack(spacing: 16) {
                    Image("SapphoLogo")
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 100, height: 100)
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                        .accessibilityHidden(true)

                    Text("Sappho")
                        .font(.sapphoTitle)
                        .foregroundColor(.sapphoTextHigh)
                        .accessibilityAddTraits(.isHeader)

                    Text("Audiobook Server")
                        .font(.sapphoSubheadline)
                        .foregroundColor(.sapphoTextMuted)
                }
                .padding(.top, 60)

                if mfaToken == nil {
                    loginForm
                } else {
                    codeForm
                }

                Spacer()
            }
        }
        .background(Color.sapphoBackground)
        .onAppear {
            // Pre-fill server URL and username from the last session so
            // a token expiry (401 → clearToken) only requires re-entering
            // the password, not everything from scratch.
            if let stored = authRepository.serverURL {
                serverURL = stored.absoluteString
            }
            if let user = authRepository.currentLoginUser {
                username = user.username
            }
        }
    }

    private var loginForm: some View {
        VStack(spacing: 20) {
            // Server URL
            VStack(alignment: .leading, spacing: 8) {
                Text("Server URL")
                    .font(.sapphoCaption)
                    .foregroundColor(.sapphoTextMuted)
                    .accessibilityHidden(true)

                TextField("https://your-server.com", text: $serverURL)
                    .textFieldStyle(SapphoTextFieldStyle())
                    .textContentType(.URL)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityLabel("Server URL")
                    .accessibilityHint("Enter the URL of your Sappho server")
            }

            // Username
            VStack(alignment: .leading, spacing: 8) {
                Text("Username")
                    .font(.sapphoCaption)
                    .foregroundColor(.sapphoTextMuted)
                    .accessibilityHidden(true)

                TextField("Username", text: $username)
                    .textFieldStyle(SapphoTextFieldStyle())
                    .textContentType(.username)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Username")
                    .accessibilityHint("Enter your username")
            }

            // Password
            VStack(alignment: .leading, spacing: 8) {
                Text("Password")
                    .font(.sapphoCaption)
                    .foregroundColor(.sapphoTextMuted)
                    .accessibilityHidden(true)

                HStack {
                    if showPassword {
                        TextField("Password", text: $password)
                            .textContentType(.password)
                            .focused($isPasswordFocused)
                            .accessibilityLabel("Password, visible")
                    } else {
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .focused($isPasswordFocused)
                            .accessibilityLabel("Password")
                    }

                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundColor(.sapphoTextMuted)
                            .growTapArea(12, 14)
                    }
                    .trimTapArea(12, 14)
                    .accessibilityLabel(showPassword ? "Hide password" : "Show password")
                }
                .padding()
                .contentShape(Rectangle())
                .onTapGesture { isPasswordFocused = true }
                .background(Color.sapphoSurface)
                .cornerRadius(10)
            }

            messages

            // Login Button
            Button {
                Task {
                    await login()
                }
            } label: {
                HStack {
                    if isLoading {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(0.8)
                    }
                    Text(isLoading ? "Connecting..." : "Login")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(SapphoPrimaryButtonStyle())
            .disabled(isLoading || !isFormValid)
            .opacity(isFormValid ? 1.0 : 0.6)
            .accessibilityLabel(isLoading ? "Connecting to server" : "Login")
            .accessibilityHint(isFormValid ? "" : "Fill in all fields to enable login")
        }
        .padding(.horizontal, 24)
    }

    /// The second step, for an account with two-step sign-in.
    private var codeForm: some View {
        VStack(spacing: 20) {
            Text("Enter the 6-digit code from your authenticator app, or a backup code.")
                .font(.sapphoSubheadline)
                .foregroundColor(.sapphoTextHigh)
                .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 8) {
                Text("Code")
                    .font(.sapphoCaption)
                    .foregroundColor(.sapphoTextMuted)
                    .accessibilityHidden(true)

                // Backup codes have letters, so no number pad.
                TextField("123456", text: $code)
                    .textFieldStyle(SapphoTextFieldStyle())
                    .textContentType(.oneTimeCode)
                    .keyboardType(.numbersAndPunctuation)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
                    .focused($isCodeFocused)
                    .submitLabel(.go)
                    .onSubmit { if !code.isEmpty { Task { await verifyCode() } } }
                    .accessibilityLabel("Code")
            }

            messages

            Button {
                Task { await verifyCode() }
            } label: {
                HStack {
                    if isLoading {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(0.8)
                    }
                    Text(isLoading ? "Checking..." : "Continue")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(SapphoPrimaryButtonStyle())
            .disabled(isLoading || code.isEmpty)
            .opacity(code.isEmpty ? 0.6 : 1.0)

            Button {
                mfaToken = nil
                errorMessage = nil
            } label: {
                Text("Back").growTapArea(16, 12)
            }
            .trimTapArea(16, 12)
            .foregroundColor(.sapphoTextMuted)
            .disabled(isLoading)
        }
        .padding(.horizontal, 24)
        .onAppear { isCodeFocused = true }
    }

    @ViewBuilder
    private var messages: some View {
        if let notice = authRepository.loginNotice, errorMessage == nil {
            Text(notice)
                .font(.sapphoCaption)
                .foregroundColor(.sapphoSuccess)
                .multilineTextAlignment(.center)
                .announces(notice)
        }

        // Error Message
        if let error = errorMessage {
            Text(error)
                .font(.sapphoCaption)
                .foregroundColor(.sapphoError)
                .multilineTextAlignment(.center)
                .accessibilityLabel("Error: \(error)")
                .announces("Error: \(error)")
        }
    }

    private var isFormValid: Bool {
        !serverURL.isEmpty && !username.isEmpty && !password.isEmpty
    }

    private func login() async {
        await signIn { try await $0.login(serverURL: $1, username: username, password: password) }
    }

    private func verifyCode() async {
        guard let mfaToken, !isLoading else { return }
        await signIn { try await $0.verifyLoginCode(serverURL: $1, mfaToken: mfaToken, code: code) }
    }

    private func signIn(_ request: (SapphoAPI, URL) async throws -> AuthResponse) async {
        guard let url = URL(string: normalizeServerURL(serverURL)) else {
            errorMessage = "Invalid server URL"
            return
        }
        guard let api = api else {
            errorMessage = "API not configured"
            return
        }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let response = try await request(api, url)

            authRepository.loginNotice = nil
            // must_change_password: the server will refuse everything but the
            // password change, so RootView shows that screen instead of Home.
            authRepository.store(
                serverURL: url,
                token: response.token,
                refreshToken: response.refreshToken,
                user: response.user,
                mustChangePassword: response.mustChangePassword == true
            )
        } catch let next as LoginCodeRequired {
            code = ""
            mfaToken = next.mfaToken
        } catch APIError.httpError(statusCode: 400, _, _) where mfaToken != nil {
            code = ""
            errorMessage = "That code didn't work. Check it and try again."
        } catch APIError.httpError(statusCode: 403, _, _) where mfaToken != nil {
            mfaToken = nil
            errorMessage = "That took too long. Please log in again."
        } catch let error as APIError {
            errorMessage = error.errorDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func normalizeServerURL(_ url: String) -> String {
        var normalized = url.trimmingCharacters(in: .whitespacesAndNewlines)

        // Add https:// if no scheme provided
        if !normalized.contains("://") {
            normalized = "https://" + normalized
        }

        // Remove trailing slash
        if normalized.hasSuffix("/") {
            normalized = String(normalized.dropLast())
        }

        return normalized
    }
}

// MARK: - Text Field Style
struct SapphoTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .fieldPadding(16)
            .background(Color.sapphoSurface)
            .cornerRadius(10)
            .foregroundColor(.sapphoTextHigh)
    }
}

#Preview {
    LoginView()
        .environment(AuthRepository())
}
