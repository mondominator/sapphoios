import SwiftUI

// MARK: - Colors
extension Color {
    // Background colors
    static let sapphoBackground = Color(hex: "0A0E1A")
    static let sapphoSurface = Color(hex: "1a1a1a")
    static let sapphoSurfaceElevated = Color(hex: "252525")

    // Primary colors
    static let sapphoPrimary = adaptive("3B82F6", highContrast: "93C5FD")
    /// The part of a progress bar that is still to come.
    static let sapphoTrack = Color(uiColor: UIColor { traits in
        UIColor.white.withAlphaComponent(traits.accessibilityContrast == .high ? 0.35 : 0.08)
    })
    /// Behind white text.
    static let sapphoPrimaryFill = adaptive("3B82F6", highContrast: "1D4ED8")

    // Text colors
    static let sapphoTextHigh = Color(hex: "E0E7F1")
    static let sapphoTextMedium = adaptive("B0B8C4", highContrast: "E5E7EB")
    static let sapphoTextMuted = adaptive("9ca3af", highContrast: "D1D5DB")

    // Accent colors
    static let sapphoSuccess = Color(hex: "22C55E")
    static let sapphoWarning = Color(hex: "F59E0B")
    static let sapphoWarningFill = adaptive("F59E0B", highContrast: "B45309")
    static let sapphoError = Color(hex: "EF4444")

    static let sapphoRating = Color(hex: "FBBF26")

    // Primary variants
    static let sapphoPrimaryLight = Color(hex: "60A5FA")
    static let sapphoPrimaryLighter = Color(hex: "87BFF8")
    static let sapphoSecondary = Color(hex: "8B5CF6")
    static let sapphoTeal = Color(hex: "06B6D4")
    static let sapphoPlayingGreen = Color(hex: "34D399")
    /// The round play button, behind a white symbol.
    static let sapphoPlayFill = adaptive("60A5FA", highContrast: "1D4ED8")
    static let sapphoPauseFill = adaptive("34D399", highContrast: "047857")
    static let sapphoSuccessLight = Color(hex: "4CD981")

    // Surface variants
    static let sapphoSurfaceSlate = Color(hex: "1E293B")
    static let sapphoBorder = adaptive("374151", highContrast: "9CA3AF")
    static let sapphoDisabled = adaptive("4B5563", highContrast: "9CA3AF")

    // Library category gradients
    static let sapphoCategoryBlueStart = Color(hex: "3B82F6")
    static let sapphoCategoryBlueEnd = Color(hex: "2563EB")
    static let sapphoCategoryTealStart = Color(hex: "26A69A")
    static let sapphoCategoryTealEnd = Color(hex: "00897B")
    static let sapphoCategoryGrayStart = Color(hex: "374151")
    static let sapphoCategoryGrayEnd = Color(hex: "1F2937")

    /// A second colour for Increase Contrast.
    private static func adaptive(_ hex: String, highContrast: String) -> Color {
        let normal = UIColor(Color(hex: hex))
        let high = UIColor(Color(hex: highContrast))
        return Color(uiColor: UIColor { $0.accessibilityContrast == .high ? high : normal })
    }

    /// See-through text, which Increase Contrast makes solid.
    func faint(_ opacity: Double) -> Color {
        let base = UIColor(self)
        return Color(uiColor: UIColor { traits in
            let color = base.resolvedColor(with: traits)
            return traits.accessibilityContrast == .high ? color : color.withAlphaComponent(opacity)
        })
    }

    // Utility
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3: // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: // ARGB (32-bit)
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (1, 1, 1, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}

// MARK: - Typography
/// All of them follow the text size of the phone; symbols only a little, because
/// their buttons stay the same.
extension SapphoFont {
    // Display fonts - large prominent text
    static let sapphoDisplayMedium = sappho(40, weight: .bold, design: .rounded)

    // Title fonts
    static let sapphoTitle = sappho(28, weight: .bold)
    static let sapphoTitleMedium = sappho(24, weight: .bold)
    static let sapphoTitleSmall = sappho(22, weight: .bold)

    // Headline fonts
    static let sapphoHeadline = sappho(20, weight: .semibold)
    static let sapphoHeadlineMedium = sappho(18, weight: .semibold)

    // Subheadline fonts
    static let sapphoSubheadline = sappho(16, weight: .medium)
    static let sapphoSubheadlineRounded = sappho(16, weight: .bold, design: .rounded)

    // Body fonts
    static let sapphoBody = sappho(15, weight: .regular)
    static let sapphoBodyMedium = sappho(15, weight: .medium)
    static let sapphoBodySemibold = sappho(15, weight: .semibold)

    // Detail fonts
    static let sapphoDetail = sappho(14, weight: .regular)
    static let sapphoDetailMedium = sappho(14, weight: .medium)
    static let sapphoDetailSemibold = sappho(14, weight: .semibold)

    // Caption fonts
    static let sapphoCaption = sappho(13, weight: .regular)
    static let sapphoCaptionSemibold = sappho(13, weight: .semibold)

    // Small fonts
    static let sapphoSmall = sappho(11, weight: .regular)
    static let sapphoSmallMedium = sappho(11, weight: .medium)

    // Tiny fonts - badges, labels
    static let sapphoTiny = sappho(10, weight: .regular)
    static let sapphoTinyBold = sappho(10, weight: .bold)
    static let sapphoTinySemibold = sappho(10, weight: .semibold)
    static let sapphoMicro = sappho(8, weight: .regular)
    static let sapphoTinyDetail = sappho(12, weight: .regular)

    // Icon fonts - for SF Symbol sizing
    static let sapphoIconXXLarge = sappho(48, maxScale: 1.25)
    static let sapphoIconXLarge = sappho(40, maxScale: 1.25)
    static let sapphoIconHuge = sappho(36, maxScale: 1.25)
    static let sapphoIconLarge = sappho(32, maxScale: 1.4)
    static let sapphoIconMedium = sappho(22, maxScale: 1.4)
    static let sapphoIconSmall = sappho(20, maxScale: 1.4)
    static let sapphoIconTiny = sappho(18, maxScale: 1.4)
    static let sapphoIconMini = sappho(12, maxScale: 1.4)

    // Player-specific fonts
    static let sapphoPlayerSpeed = sappho(48, weight: .bold, design: .rounded, maxScale: 1.5)
    static let sapphoPlayerTimerDisplay = sappho(40, weight: .bold, design: .rounded)
    static let sapphoPlayerTimerLabel = sappho(20, weight: .semibold, design: .rounded)
    static let sapphoPlayerPlayButton = sappho(28, maxScale: 1.4)
}

// MARK: - View Modifiers
struct SapphoPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.sapphoSubheadline)
            .foregroundColor(.white)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(Color.sapphoPrimaryFill)
            .cornerRadius(10)
            .opacity(configuration.isPressed ? 0.8 : 1.0)
    }
}


// MARK: - Common Components
struct LoadingView: View {
    var message: String = "Loading..."

    var body: some View {
        VStack(spacing: 16) {
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .sapphoPrimary))
                .scaleEffect(1.2)
                .accessibilityHidden(true)
            Text(message)
                .font(.sapphoCaption)
                .foregroundColor(.sapphoTextMuted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.sapphoBackground)
    }
}

struct ErrorView: View {
    let message: String
    let retryAction: (() -> Void)?

    var body: some View {
        ScrollIfNeeded {
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.sapphoIconXXLarge)
                    .foregroundColor(.sapphoError)
                    .accessibilityHidden(true)

                Text(message)
                    .font(.sapphoBody)
                    .foregroundColor(.sapphoTextMedium)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                if let retry = retryAction {
                    Button("Retry", action: retry)
                        .buttonStyle(SapphoPrimaryButtonStyle())
                }
            }
        }
        .announces(message)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.sapphoBackground)
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        ScrollIfNeeded {
            VStack(spacing: 16) {
                Image(systemName: icon)
                    .font(.sapphoIconXXLarge)
                    .foregroundColor(.sapphoTextMuted)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.sapphoHeadline)
                    .foregroundColor(.sapphoTextHigh)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)

                Text(message)
                    .font(.sapphoBody)
                    .foregroundColor(.sapphoTextMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.sapphoBackground)
    }
}
