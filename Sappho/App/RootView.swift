import SwiftUI

struct RootView: View {
    @Environment(AuthRepository.self) private var authRepository
    @Environment(PhoneNotifications.self) private var phoneNotifications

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
            phoneNotifications.accountChanged()
        }
        // An expired sign-in keeps the account.
        .onChange(of: authRepository.isAuthenticated) {
            phoneNotifications.accountChanged()
        }
    }
}

#Preview {
    let authRepository = AuthRepository()
    RootView()
        .environment(authRepository)
        .environment(PhoneNotifications(api: SapphoAPI(authRepository: authRepository), authRepository: authRepository))
}
