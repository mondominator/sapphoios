import SwiftUI

struct RootView: View {
    @Environment(AuthRepository.self) private var authRepository

    var body: some View {
        Group {
            if authRepository.isAuthenticated && authRepository.mustChangePassword {
                ChangePasswordRequiredView()
            } else if authRepository.isAuthenticated {
                MainView()
            } else {
                LoginView()
            }
        }
        .animation(.easeInOut, value: authRepository.isAuthenticated)
        .animation(.easeInOut, value: authRepository.mustChangePassword)
        // Logout or a different account: drop the old account's Wrap and
        // close its story before anything else can show it.
        .onChange(of: authRepository.accountKey) { _, newAccount in
            WrapViewModel.shared.accountChanged(to: newAccount)
        }
    }
}

#Preview {
    RootView()
        .environment(AuthRepository())
}
