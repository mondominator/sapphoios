import SwiftUI
import CoreImage

// MARK: - Theme

/// Background, text and secondary-text colours of one card.
struct WrapTheme: Equatable {
    let background: Color
    let text: Color
    let secondary: Color

    init(_ background: String, _ text: String, _ secondary: String) {
        self.background = Color(hex: background)
        self.text = Color(hex: text)
        self.secondary = Color(hex: secondary)
    }

    init(palette: WrapPalette) {
        func color(_ hsb: WrapPalette.HSB) -> Color {
            Color(hue: hsb.hue, saturation: hsb.saturation, brightness: hsb.brightness)
        }
        background = color(palette.background)
        text = color(palette.text)
        secondary = color(palette.secondary)
    }

    static let purple = WrapTheme("26215C", "EEEDFE", "AFA9EC")
    static let teal = WrapTheme("04342C", "E1F5EE", "9FE1CB")
    static let coral = WrapTheme("4A1B0C", "FAECE7", "F5C4B3")
    static let amber = WrapTheme("412402", "FAEEDA", "FAC775")
    static let charcoal = WrapTheme("2C2C2A", "F1EFE8", "B4B2A9")
    static let pink = WrapTheme("4B1528", "FBEAF0", "F4C0D1")
    static let navy = WrapTheme("042C53", "E6F1FB", "B5D4F4")
}

// MARK: - Story

/// The full-screen Wrap story: tap right/left half for next/previous, hold to
/// pause, swipe down or X to close, ~6 s per card.
struct WrapStoryView: View {
    let wrap: Wrap
    let onClose: () -> Void

    @Environment(\.sapphoAPI) private var api
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var index = 0
    @State private var progress: Double = 0
    @State private var isHolding = false
    @State private var pressStart: Date?
    @State private var dragOffset: CGFloat = 0
    @State private var coverTheme: WrapTheme?
    @State private var topCover: UIImage?

    static let secondsPerCard: Double = 6
    private static let tick: Double = 0.05

    private var cards: [WrapCard] { WrapPolicy.cards(for: wrap) }
    private var card: WrapCard { cards[min(index, cards.count - 1)] }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                stage(size: geo.size)
                chrome
            }
            .background(theme(for: card).background.ignoresSafeArea())
            .offset(y: dragOffset)
        }
        .statusBarHidden()
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
        .task { await loadTopCover() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(Int(Self.tick * 1000)))
                advanceClock()
            }
        }
    }

    // MARK: Layout

    @ViewBuilder
    private func stage(size: CGSize) -> some View {
        if typeSize.isAccessibilitySize {
            // Text this large may not fit: the card scrolls and waits. The
            // swipe down that closes the story would be a scroll here.
            ScrollView {
                cardView
                    .frame(minHeight: size.height)
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap in
                        if tap.location.x < size.width / 2 { goPrevious() } else { goNext() }
                    })
            }
            .id(index)
        } else {
            pressableStage(width: size.width)
        }
    }

    private var cardView: some View {
        WrapCardView(card: card, wrap: wrap, theme: theme(for: card), topCover: topCover)
    }

    private func pressableStage(width: CGFloat) -> some View {
        let theme = theme(for: card)
        return ZStack {
            theme.background.ignoresSafeArea()
            cardView
                .id(index)
                .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: index)
        .contentShape(Rectangle())
        .gesture(pressGesture(width: width))
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Next card") { goNext() }
        .accessibilityAction(named: "Previous card") { goPrevious() }
    }

    private var chrome: some View {
        let theme = theme(for: card)
        return VStack(spacing: 4) {
            HStack(spacing: 4) {
                ForEach(cards.indices, id: \.self) { i in
                    GeometryReader { bar in
                        Capsule().fill(theme.text.opacity(0.25))
                            .overlay(alignment: .leading) {
                                Capsule().fill(theme.text)
                                    .frame(width: bar.size.width * fill(for: i))
                            }
                    }
                    .frame(height: 3)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Card")
            .accessibilityValue("\(index + 1) of \(cards.count)")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: goNext()
                case .decrement: goPrevious()
                @unknown default: break
                }
            }
            .padding(.top, 8)

            HStack {
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.sappho(18, weight: .semibold, maxScale: 1.6))
                        .foregroundColor(theme.text)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, 12)
    }

    private func fill(for i: Int) -> CGFloat {
        if i < index { return 1 }
        if i == index { return progress }
        return 0
    }

    func theme(for card: WrapCard) -> WrapTheme {
        switch card {
        case .intro, .summary: return .purple
        case .totalTime: return .teal
        case .finished: return .coral
        case .bookOfTheYear: return coverTheme ?? .amber
        case .topBooks: return .charcoal
        case .authorAndGenre: return .pink
        case .habits: return .navy
        }
    }

    // MARK: Controls

    private func pressGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if pressStart == nil { pressStart = Date() }
                isHolding = true
                dragOffset = max(0, value.translation.height)
            }
            .onEnded { value in
                let held = Date().timeIntervalSince(pressStart ?? Date())
                pressStart = nil
                isHolding = false
                let down = value.translation.height
                if down > 120 || (down > 40 && value.predictedEndTranslation.height > 300) {
                    onClose()
                    return
                }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { dragOffset = 0 }
                let moved = abs(value.translation.width) + abs(value.translation.height)
                guard held < 0.3, moved < 12 else { return } // a hold or a drag: just resume
                if value.location.x < width / 2 { goPrevious() } else { goNext() }
            }
    }

    private func goNext() {
        guard index < cards.count - 1 else { return } // the summary stays put
        index += 1
        progress = 0
    }

    private func goPrevious() {
        if index > 0 { index -= 1 }
        progress = 0
    }

    private func advanceClock() {
        // Paused while held, with very large text, and under VoiceOver (it
        // reads at its own pace).
        guard !isHolding, !typeSize.isAccessibilitySize, !UIAccessibility.isVoiceOverRunning, progress < 1 else { return }
        progress = min(1, progress + Self.tick / Self.secondsPerCard)
        if progress >= 1, index < cards.count - 1 { goNext() }
    }

    // MARK: Cover

    private func loadTopCover() async {
        guard let id = wrap.topBooks.first?.id, let api, let url = api.coverURL(for: id) else { return }
        var image = ImageCache.shared.image(for: url.absoluteString)
        if image == nil {
            var request = URLRequest(url: url)
            api.authHeaders.forEach { request.setValue($1, forHTTPHeaderField: $0) }
            if let (data, response) = try? await URLSession.shared.data(for: request),
               let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
               let loaded = UIImage(data: data) {
                ImageCache.shared.setImage(loaded, for: url.absoluteString)
                image = loaded
            }
        }
        guard let image else { return }
        topCover = image
        if let average = WrapCoverColor.average(of: image) {
            coverTheme = WrapTheme(palette: .forCover(average: average))
        }
    }
}

/// The average colour of a cover (Core Image `CIAreaAverage`).
enum WrapCoverColor {
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])

    static func average(of image: UIImage) -> (red: Double, green: Double, blue: Double)? {
        guard let input = CIImage(image: image),
              let filter = CIFilter(name: "CIAreaAverage", parameters: [
                kCIInputImageKey: input,
                kCIInputExtentKey: CIVector(cgRect: input.extent),
              ]),
              let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return (Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
    }
}

// MARK: - Entrance

/// Fades and lifts content in, staggered by `delay`. Under Reduce Motion it
/// only fades.
private struct WrapEntrance: ViewModifier {
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 16)
            .onAppear {
                withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .easeOut(duration: 0.5).delay(delay)) {
                    shown = true
                }
            }
    }
}

private extension View {
    func entrance(_ step: Int) -> some View {
        modifier(WrapEntrance(delay: 0.12 * Double(step)))
    }
}

// MARK: - Cards

private enum WrapType {
    static func big(_ size: CGFloat = 56) -> SapphoFont { .sappho(size, weight: .heavy, maxScale: 1.2) }
    static let lead = SapphoFont.sappho(24, weight: .semibold)
    static let body = SapphoFont.sappho(20, weight: .medium)
    static let label = SapphoFont.sappho(15, weight: .semibold)
}

struct WrapCardView: View {
    let card: WrapCard
    let wrap: Wrap
    let theme: WrapTheme
    let topCover: UIImage?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            switch card {
            case .intro: intro
            case .totalTime: totalTime
            case .finished: finished
            case .bookOfTheYear: bookOfTheYear
            case .topBooks: topBooks
            case .authorAndGenre: authorAndGenre
            case .habits: habits
            case .summary: WrapSummaryCard(wrap: wrap, cover: topCover, theme: theme, forExport: false)
            }
        }
        .foregroundColor(theme.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 28)
        .padding(.top, 72)
        .padding(.bottom, 40)
    }

    private func big(_ text: String, size: CGFloat = 56) -> some View {
        Text(text)
            .font(WrapType.big(size))
            .adaptiveLineLimit(2)
            .minimumScaleFactor(0.5)
    }

    private func secondary(_ text: String) -> some View {
        Text(text)
            .font(WrapType.body)
            .foregroundColor(theme.secondary)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(WrapType.label)
            .foregroundColor(theme.secondary)
            .textCase(nil)
    }

    // 1
    private var intro: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer()
            label("Sappho").entrance(0)
            Text("Your \(String(wrap.year)), wrapped")
                .font(WrapType.big(52))
                .adaptiveLineLimit(3)
                .minimumScaleFactor(0.6)
                .entrance(1)
            if let since = wrap.since.flatMap({ WrapFormat.monthDay($0) }) {
                secondary("Since \(since)").entrance(2)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    // 2
    private var totalTime: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            Text("You listened for").font(WrapType.lead).entrance(0)
            big(WrapFormat.hours(wrap.totalSeconds), size: 64).entrance(1)
            if let days = WrapFormat.days(wrap.totalSeconds) {
                secondary("That's \(days)").entrance(2)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    // 3
    private var finished: some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer()
            if wrap.booksFinished > 0 {
                Text("You finished").font(WrapType.lead).entrance(0)
                big(WrapFormat.books(wrap.booksFinished), size: 64).entrance(1)
                if wrap.booksStarted > 0 {
                    secondary("and started \(wrap.booksStarted) more").entrance(2)
                }
            } else {
                Text("You started").font(WrapType.lead).entrance(0)
                big(WrapFormat.books(wrap.booksStarted), size: 64).entrance(1)
            }
            if let longest = wrap.longestFinished {
                VStack(alignment: .leading, spacing: 4) {
                    label("Longest")
                    Text("\(longest.title), \(WrapFormat.shortHours(longest.durationSeconds))")
                        .font(WrapType.body)
                        .foregroundColor(theme.secondary)
                        .adaptiveLineLimit(3)
                }
                .padding(.top, 20)
                .entrance(3)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    // 4
    @ViewBuilder
    private var bookOfTheYear: some View {
        if let book = wrap.topBooks.first {
            VStack(alignment: .leading, spacing: 14) {
                Spacer(minLength: 0)
                label("Book of the year").entrance(0)
                GeometryReader { geo in
                    let side = min(geo.size.width, geo.size.height, 300)
                    CoverImage(audiobookId: book.id, cornerRadius: 12, contentMode: .fill)
                        .frame(width: side, height: side)
                        .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                // In a scroll view it has no height of its own.
                .frame(height: typeSize.isAccessibilitySize ? 200 : nil)
                .frame(maxHeight: 300)
                .entrance(1)
                .accessibilityHidden(true)
                Text(book.title)
                    .font(.sappho(30, weight: .heavy))
                    .adaptiveLineLimit(3)
                    .minimumScaleFactor(0.7)
                    .entrance(2)
                secondary([book.author, WrapFormat.hours(book.seconds)].compactMap { $0 }.joined(separator: " · "))
                    .adaptiveLineLimit(2)
                    .entrance(3)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        }
    }

    // 5
    private var topBooks: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer(minLength: 0)
            Text("Your top \(wrap.topBooks.count)")
                .font(.sappho(40, weight: .heavy))
                .entrance(0)
            ForEach(Array(wrap.topBooks.enumerated()), id: \.element.id) { rank, book in
                AdaptiveStack(spacing: 14) {
                    Text("\(rank + 1)")
                        .font(.sappho(26, weight: .heavy))
                        .monospacedDigit()
                        .frame(minWidth: 26, alignment: .leading)
                    CoverImage(audiobookId: book.id, cornerRadius: 6, contentMode: .fill)
                        .frame(width: 56, height: 56)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(book.title)
                            .font(.sappho(17, weight: .semibold))
                            .adaptiveLineLimit(2)
                        Text([book.author, WrapFormat.shortHours(book.seconds)].compactMap { $0 }.joined(separator: " · "))
                            .font(.sappho(14, weight: .medium))
                            .foregroundColor(theme.secondary)
                            .adaptiveLineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .entrance(rank + 1)
            }
            Spacer(minLength: 0)
        }
    }

    // 6
    private var authorAndGenre: some View {
        VStack(alignment: .leading, spacing: 10) {
            Spacer()
            if let author = wrap.topAuthor {
                VStack(alignment: .leading, spacing: 8) {
                    label("Top author")
                    big(author.name, size: 44).adaptiveLineLimit(3)
                    secondary("\(WrapFormat.hours(author.seconds)) across \(WrapFormat.books(author.bookCount))")
                }
                .accessibilityElement(children: .combine)
                .entrance(0)
            }
            if wrap.topAuthor != nil && wrap.topGenre != nil {
                Spacer().frame(height: 28)
            }
            if let genre = wrap.topGenre {
                VStack(alignment: .leading, spacing: 8) {
                    label("Top genre")
                    big(genre.name, size: 44).adaptiveLineLimit(3)
                    secondary(WrapFormat.hours(genre.seconds))
                }
                .accessibilityElement(children: .combine)
                .entrance(1)
            }
            Spacer()
        }
    }

    // 7
    private var habits: some View {
        VStack(alignment: .leading, spacing: 10) {
            Spacer()
            if let type = wrap.listenerType {
                VStack(alignment: .leading, spacing: 8) {
                    Text(type.intro).font(WrapType.lead)
                    big(type.title, size: 56)
                    if let hour = wrap.peakHour {
                        secondary("Most of it around \(WrapFormat.hourOfDay(hour))")
                    }
                }
                .accessibilityElement(children: .combine)
                .entrance(0)
                Spacer().frame(height: 28)
            }
            if let day = wrap.biggestDay {
                stat("Biggest day",
                     [WrapFormat.monthDay(day.date), WrapFormat.hours(day.seconds)].compactMap { $0 }.joined(separator: " · "))
                    .entrance(1)
            }
            if WrapPolicy.showsStreak(wrap) {
                stat("Longest streak", WrapFormat.streak(wrap.longestStreakDays))
                    .entrance(2)
            }
            Spacer()
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            label(title)
            Text(value).font(.sappho(30, weight: .bold))
        }
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Summary (card 8, also the shared image)

struct WrapSummaryCard: View {
    let wrap: Wrap
    let cover: UIImage?
    let theme: WrapTheme
    /// The shared image: no Share button, no animation, own background.
    let forExport: Bool

    @State private var shareImage: Image?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            Text("My \(String(wrap.year)) on Sappho")
                .font(.sappho(34, weight: .heavy))
                .adaptiveLineLimit(2)
                .minimumScaleFactor(0.7)
                .padding(.bottom, 24)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading),
                                     count: typeSize.isAccessibilitySize ? 1 : 2),
                      alignment: .leading, spacing: 22) {
                tile("Listened", WrapFormat.hours(wrap.totalSeconds))
                if wrap.booksFinished > 0 {
                    tile("Finished", WrapFormat.books(wrap.booksFinished))
                } else if wrap.booksStarted > 0 {
                    tile("Started", WrapFormat.books(wrap.booksStarted))
                }
                if let author = wrap.topAuthor { tile("Top author", author.name) }
                if let genre = wrap.topGenre { tile("Top genre", genre.name) }
                if let type = wrap.listenerType { tile("Listener", type.title) }
                if WrapPolicy.showsStreak(wrap) { tile("Longest streak", WrapFormat.streak(wrap.longestStreakDays)) }
            }

            if let book = wrap.topBooks.first {
                HStack(spacing: 14) {
                    if let cover {
                        Image(uiImage: cover)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Book of the year")
                            .font(WrapType.label)
                            .foregroundColor(theme.secondary)
                        Text(book.title)
                            .font(.sappho(19, weight: .bold))
                            .adaptiveLineLimit(2)
                    }
                }
                .accessibilityElement(children: .combine)
                .padding(.top, 26)
            }

            Spacer(minLength: 0)

            if !forExport {
                shareButton
            }
        }
        .foregroundColor(theme.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .task(id: cover == nil) {
            guard !forExport else { return }
            shareImage = renderShareImage()
        }
    }

    private func tile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(WrapType.label)
                .foregroundColor(theme.secondary)
            Text(value)
                .font(.sappho(22, weight: .bold))
                .adaptiveLineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var shareButton: some View {
        if let shareImage {
            ShareLink(item: shareImage,
                      preview: SharePreview("My \(String(wrap.year)) on Sappho", image: shareImage)) {
                Label("Share", systemImage: "square.and.arrow.up")
                    .font(.sappho(17, weight: .semibold))
                    .foregroundColor(theme.background)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(Capsule().fill(theme.text))
            }
        }
    }

    @MainActor
    private func renderShareImage() -> Image? {
        let card = WrapSummaryCard(wrap: wrap, cover: cover, theme: theme, forExport: true)
            .padding(.horizontal, 32)
            .padding(.vertical, 56)
            .frame(width: 390, height: 693)
            .background(theme.background)
            .environment(\.colorScheme, .dark)
            // The same picture for everyone.
            .dynamicTypeSize(.large)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        guard let uiImage = renderer.uiImage else { return nil }
        return Image(uiImage: uiImage)
    }
}
