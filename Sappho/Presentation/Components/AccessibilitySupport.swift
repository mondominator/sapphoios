import SwiftUI

// MARK: - Text that follows the phone's text size

/// A font of the app's own size at the normal text size, which grows and
/// shrinks with the text size chosen on the phone. `Font.system(size:)` alone
/// stays the same.
struct SapphoFont {
    let size: CGFloat
    var weight: Font.Weight = .regular
    var design: Font.Design = .default
    /// For symbols in buttons of a fixed size and for very large display text.
    var maxScale: CGFloat = .infinity

    static func sappho(
        _ size: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default,
        maxScale: CGFloat = .infinity
    ) -> SapphoFont {
        SapphoFont(size: size, weight: weight, design: design, maxScale: maxScale)
    }

    func bold() -> SapphoFont {
        SapphoFont(size: size, weight: .bold, design: design, maxScale: maxScale)
    }

    /// For a symbol in a tile or button that stays the same size.
    func limited(to scale: CGFloat) -> SapphoFont {
        SapphoFont(size: size, weight: weight, design: design, maxScale: scale)
    }

    /// The system style nearest in size: large text grows less than small text.
    var textStyle: Font.TextStyle {
        switch size {
        case 32...: .largeTitle
        case 26..<32: .title
        case 22..<26: .title2
        case 20..<22: .title3
        case 17..<20: .body
        case 16..<17: .callout
        case 14..<16: .subheadline
        case 13..<14: .footnote
        case 12..<13: .caption
        default: .caption2
        }
    }
}

private struct SapphoFontModifier: ViewModifier {
    private let font: SapphoFont
    @ScaledMetric private var size: CGFloat

    init(_ font: SapphoFont) {
        self.font = font
        _size = ScaledMetric(wrappedValue: font.size, relativeTo: font.textStyle)
    }

    func body(content: Content) -> some View {
        content.font(.system(
            size: min(size, font.size * font.maxScale),
            weight: font.weight,
            design: font.design
        ))
    }
}

extension View {
    func font(_ font: SapphoFont) -> some View {
        modifier(SapphoFontModifier(font))
    }

    /// A line limit for the usual text sizes. Larger text gets a line more,
    /// the accessibility sizes wrap.
    func adaptiveLineLimit(_ lines: Int, accessibility: Int? = nil) -> some View {
        modifier(AdaptiveLineLimit(lines: lines, accessibilityLines: accessibility))
    }

    /// A fixed height for the usual text sizes; larger text gets the height
    /// it needs, but never less.
    func adaptiveHeight(_ height: CGFloat) -> some View {
        modifier(AdaptiveHeight(height: height))
    }
}

private struct AdaptiveLineLimit: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    let lines: Int
    let accessibilityLines: Int?

    func body(content: Content) -> some View {
        content.lineLimit(typeSize.isAccessibilitySize ? accessibilityLines : typeSize > .large ? lines + 1 : lines)
    }
}

private struct AdaptiveHeight: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    let height: CGFloat

    func body(content: Content) -> some View {
        if typeSize.isAccessibilitySize {
            content.padding(.vertical, 8).frame(minHeight: height)
        } else if typeSize > .large {
            content.frame(minHeight: height)
        } else {
            content.frame(height: height)
        }
    }
}

// MARK: - Layout

/// Side by side at the usual text sizes, one below the other at the
/// accessibility sizes.
struct AdaptiveStack<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var alignment: VerticalAlignment = .center
    var verticalAlignment: HorizontalAlignment = .leading
    var spacing: CGFloat?
    var verticalSpacing: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: verticalAlignment, spacing: verticalSpacing ?? spacing))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout { content }
    }
}

/// Things an accessibility size has no room for and nobody misses: the spacer
/// of a row that became a column, its arrow.
struct UsualSizeOnly<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: Content

    var body: some View {
        if !typeSize.isAccessibilitySize { content }
    }
}

/// The content as it is where it fits, else the same content scrolling.
struct ScrollIfNeeded<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
    }
}

/// A sheet of a fixed height at the usual text sizes, a full one at the
/// accessibility sizes.
private struct AdaptiveDetent: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize
    let detent: PresentationDetent

    func body(content: Content) -> some View {
        content.presentationDetents([typeSize.isAccessibilitySize ? .large : detent])
    }
}

extension View {
    func adaptiveDetent(_ detent: PresentationDetent) -> some View {
        modifier(AdaptiveDetent(detent: detent))
    }

    /// Makes the button around this label larger to the finger, not to the
    /// eye. Needs `trimTapArea` with the same numbers on the button.
    func growTapArea(_ horizontal: CGFloat, _ vertical: CGFloat) -> some View {
        padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .contentShape(Rectangle())
    }

    func trimTapArea(_ horizontal: CGFloat, _ vertical: CGFloat) -> some View {
        padding(.horizontal, -horizontal)
            .padding(.vertical, -vertical)
    }

    /// Padding around a text field that starts typing when it is tapped.
    func fieldPadding(_ length: CGFloat) -> some View {
        modifier(FieldPadding(length: length))
    }
}

private struct FieldPadding: ViewModifier {
    let length: CGFloat
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .padding(length)
            .contentShape(Rectangle().inset(by: -2))
            .onTapGesture { isFocused = true }
    }
}

// MARK: - Motion

enum Motion {
    /// The animation, or none for people who asked for less motion.
    static func animation(_ animation: Animation) -> Animation? {
        UIAccessibility.isReduceMotionEnabled ? nil : animation
    }

    /// A move or zoom, or a plain fade.
    static func transition(_ transition: AnyTransition) -> AnyTransition {
        UIAccessibility.isReduceMotionEnabled ? .opacity : transition
    }
}

// MARK: - VoiceOver

enum VoiceOver {
    /// Says something that appeared or finished without the focus being on it.
    static func announce(_ message: String) {
        guard !message.isEmpty else { return }
        DispatchQueue.main.async {
            guard UIAccessibility.isVoiceOverRunning else { return }
            var text = AttributedString(message)
            // Not cut off by the reading of the button that was just pressed.
            text.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(text).post()
        }
    }
}

extension View {
    /// Announces a message when it appears or changes.
    func announces(_ message: String?) -> some View {
        onChange(of: message, initial: true) { _, new in
            if let new { VoiceOver.announce(new) }
        }
    }

    /// The position in a book or chapter as one element that swipes up and
    /// down move, with the times in words.
    func playbackPositionAccessibility(
        label: String,
        position: TimeInterval,
        duration: TimeInterval,
        step: @escaping (_ forward: Bool) -> Void
    ) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(SpokenText.position(position, of: duration))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    step(true)
                case .decrement:
                    step(false)
                @unknown default:
                    break
                }
            }
    }

    /// One spoken sentence instead of the pieces of a card or row.
    func spoken(as label: String) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }
}
