import SwiftUI

/// Dismissible Wrap banner at the top of Home (dismissal is per year).
struct WrapBannerView: View {
    let wrap: Wrap
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: 14) {
                    Image(systemName: "sparkles")
                        .font(.sappho(22, weight: .semibold))
                        .foregroundColor(WrapTheme.purple.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your \(String(wrap.year)), wrapped")
                            .font(.sappho(17, weight: .bold))
                            .foregroundColor(WrapTheme.purple.text)
                        Text("See your year in listening")
                            .font(.sapphoCaption)
                            .foregroundColor(WrapTheme.purple.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 16)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Your \(String(wrap.year)), wrapped")
            .accessibilityHint("Opens your year in listening")

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.sappho(14, weight: .semibold))
                    .foregroundColor(WrapTheme.purple.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Hide your \(String(wrap.year)) banner")
            .padding(.trailing, 4)
        }
        .background(RoundedRectangle(cornerRadius: 14).fill(WrapTheme.purple.background))
        .padding(.horizontal, 16)
    }
}

/// Permanent Wrap entry in Profile while the window is open (not dismissible).
struct WrapProfileRow: View {
    let wrap: Wrap
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.sappho(18, weight: .semibold))
                    .foregroundColor(WrapTheme.purple.secondary)
                Text("Your \(String(wrap.year)), wrapped")
                    .font(.sappho(16, weight: .semibold))
                    .foregroundColor(WrapTheme.purple.text)
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.sappho(13, weight: .semibold))
                    .foregroundColor(WrapTheme.purple.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 12).fill(WrapTheme.purple.background))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Your \(String(wrap.year)), wrapped")
        .accessibilityHint("Opens your year in listening")
        .padding(.horizontal, 16)
    }
}
