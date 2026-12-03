import Foundation

/// The cards of the Wrap story, in play order.
enum WrapCard: Equatable, CaseIterable {
    case intro
    case totalTime
    case finished
    case bookOfTheYear
    case topBooks
    case authorAndGenre
    case habits
    case summary
}

/// Pure rules for Wrap: which cards play and when the entry points show.
enum WrapPolicy {
    /// Cards whose data is missing are skipped; intro, total time and the
    /// summary always play.
    static func cards(for wrap: Wrap) -> [WrapCard] {
        WrapCard.allCases.filter { card in
            switch card {
            case .intro, .summary:
                return true
            case .totalTime:
                return wrap.totalSeconds > 0
            case .finished:
                return wrap.booksFinished > 0 || wrap.booksStarted > 0
            case .bookOfTheYear:
                return !wrap.topBooks.isEmpty
            case .topBooks:
                // One book is already the book of the year; a list of one
                // would repeat it.
                return wrap.topBooks.count >= 2
            case .authorAndGenre:
                return wrap.topAuthor != nil || wrap.topGenre != nil
            case .habits:
                return wrap.listenerType != nil || wrap.biggestDay != nil || WrapPolicy.showsStreak(wrap)
            }
        }
    }

    /// A one-day "streak" is not worth a line.
    static func showsStreak(_ wrap: Wrap) -> Bool {
        wrap.longestStreakDays >= 2
    }

    /// Profile row: eligible, and the window is open (admins preview any time).
    /// No wrap at all (older server 404, any error) shows nothing.
    static func showsEntry(_ wrap: Wrap?, isAdmin: Bool) -> Bool {
        guard let wrap, wrap.eligible else { return false }
        return wrap.window.open || isAdmin
    }

    /// Home banner: like the Profile row, until dismissed for that year.
    static func showsBanner(_ wrap: Wrap?, isAdmin: Bool, dismissals: WrapDismissals) -> Bool {
        guard let wrap, showsEntry(wrap, isAdmin: isAdmin) else { return false }
        return !dismissals.isDismissed(year: wrap.year)
    }
}

/// Banner dismissals, remembered per year on the device, so next December's
/// Wrap shows again.
struct WrapDismissals {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func key(year: Int) -> String { "wrapDismissed.\(year)" }

    func isDismissed(year: Int) -> Bool {
        defaults.bool(forKey: Self.key(year: year))
    }

    func dismiss(year: Int) {
        defaults.set(true, forKey: Self.key(year: year))
    }
}

/// Number and date copy for the cards. Sentence case, no exclamation marks.
enum WrapFormat {
    /// "312 hours", "1 hour"; under an hour, "30 minutes".
    static func hours(_ seconds: Int) -> String {
        if seconds < 3600 {
            let minutes = max(1, Int((Double(seconds) / 60).rounded()))
            return minutes == 1 ? "1 minute" : "\(minutes) minutes"
        }
        let hours = Int((Double(seconds) / 3600).rounded())
        return hours == 1 ? "1 hour" : "\(hours.formatted()) hours"
    }

    /// "45 h" or, under an hour, "40 min". For lists and detail lines.
    static func shortHours(_ seconds: Int) -> String {
        if seconds < 3600 {
            return "\(max(1, Int((Double(seconds) / 60).rounded()))) min"
        }
        return "\(Int((Double(seconds) / 3600).rounded())) h"
    }

    /// "13 days", "1.5 days", "1 day"; nil under a day (no comparison then).
    static func days(_ seconds: Int) -> String? {
        let days = Double(seconds) / 86400
        guard days >= 1 else { return nil }
        if days >= 10 {
            let whole = Int(days.rounded(.down))
            return "\(whole) days"
        }
        let tenths = (days * 10).rounded(.down) / 10
        if tenths == tenths.rounded(.down) {
            let whole = Int(tenths)
            return whole == 1 ? "1 day" : "\(whole) days"
        }
        return String(format: "%.1f days", tenths)
    }

    static func books(_ count: Int) -> String {
        count == 1 ? "1 book" : "\(count) books"
    }

    static func streak(_ days: Int) -> String {
        days == 1 ? "1 day" : "\(days) days"
    }

    /// "2026-03-20" → "Mar 20" (in the given locale's order).
    static func monthDay(_ isoDate: String, locale: Locale = .current) -> String? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: isoDate) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter.string(from: date)
    }

    /// 22 → "10 PM" (or "22:00" in 24-hour locales).
    static func hourOfDay(_ hour: Int, locale: Locale = .current) -> String {
        var components = DateComponents()
        components.hour = hour
        let calendar = Calendar(identifier: .gregorian)
        guard let date = calendar.date(from: components) else { return "\(hour):00" }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("j")
        let text = formatter.string(from: date)
        // 24-hour locales give a bare "22"; read as a time, it needs ":00".
        return text.allSatisfy(\.isNumber) ? "\(text):00" : text
    }
}

/// Colours for the book-of-the-year card, from the cover's average colour:
/// the same hue, darkened so near-white text on it stays legible.
struct WrapPalette: Equatable {
    struct HSB: Equatable {
        var hue: Double
        var saturation: Double
        var brightness: Double
    }

    static let maxBackgroundBrightness = 0.32

    var background: HSB
    var text: HSB
    var secondary: HSB

    var backgroundBrightness: Double { background.brightness }
    var textBrightness: Double { text.brightness }

    static func forCover(average: (red: Double, green: Double, blue: Double)) -> WrapPalette {
        let hsb = hsb(red: average.red, green: average.green, blue: average.blue)
        let background = HSB(
            hue: hsb.hue,
            saturation: min(hsb.saturation, 0.75),
            brightness: min(max(hsb.brightness * 0.45, 0.14), maxBackgroundBrightness)
        )
        let text = HSB(hue: hsb.hue, saturation: min(hsb.saturation, 0.10), brightness: 0.97)
        let secondary = HSB(hue: hsb.hue, saturation: min(hsb.saturation, 0.30), brightness: 0.88)
        return WrapPalette(background: background, text: text, secondary: secondary)
    }

    private static func hsb(red r: Double, green g: Double, blue b: Double) -> HSB {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC
        var hue = 0.0
        if delta > 0 {
            if maxC == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == g {
                hue = (b - r) / delta + 2
            } else {
                hue = (r - g) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        let saturation = maxC == 0 ? 0 : delta / maxC
        return HSB(hue: hue, saturation: saturation, brightness: maxC)
    }
}
