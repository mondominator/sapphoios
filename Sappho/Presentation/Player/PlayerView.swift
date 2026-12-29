import SwiftUI
import AVKit

struct PlayerView: View {
    @Environment(AudioPlayerService.self) private var audioPlayer
    @Binding var showFullPlayer: Bool

    @AppStorage("skipForwardSeconds") private var skipForwardSeconds = 30
    @AppStorage("skipBackwardSeconds") private var skipBackwardSeconds = 15

    @AppStorage("showChapterProgress") private var showChapterProgress = true

    @State private var showSpeedPicker = false
    @State private var showSleepTimer = false
    @State private var showChapters = false
    @State private var showHistory = false
    @State private var dragOffset: CGFloat = 0
    @State private var isPulsing = false
    @State private var isSeeking = false
    @State private var seekPosition: TimeInterval = 0
    @State private var gradientPhase: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var isTitleFocused: Bool

    var body: some View {
        if let audiobook = audioPlayer.currentAudiobook {
            ZStack {
                Color.sapphoBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                // Drag handle + Header (outside drag gesture)
                VStack(spacing: 0) {
                    Capsule()
                        .fill(Color.sapphoTextMuted.opacity(0.5))
                        .frame(width: 36, height: 5)
                        .padding(.top, 8)

                    HStack {
                        Button {
                            showFullPlayer = false
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.sapphoHeadline.limited(to: 1.6))
                                .foregroundColor(.sapphoTextHigh)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Minimize player")

                        Spacer()

                        if audioPlayer.isPlaying && audioPlayer.isBuffering {
                            ProgressView()
                                .tint(.sapphoTextMuted)
                                .accessibilityLabel("Buffering")
                        } else if audioPlayer.isPlaying {
                            PlayingAnimationBars()
                                .accessibilityHidden(true)
                        }

                        Spacer()

                        // AirPlay (matches Cast button position on Android)
                        AirPlayButton()
                            .frame(width: 44, height: 44)
                            .accessibilityLabel("AirPlay")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                }

                GeometryReader { geometry in
                    content(audiobook, height: geometry.size.height)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .offset(y: dragOffset)
            .gesture(
                DragGesture()
                    .onChanged { value in
                        if value.translation.height > 0 {
                            dragOffset = value.translation.height
                        }
                    }
                    .onEnded { value in
                        if value.translation.height > 120 {
                            showFullPlayer = false
                            dragOffset = 0
                        } else {
                            withAnimation(.interactiveSpring()) {
                                dragOffset = 0
                            }
                        }
                    }
            )
            } // end ZStack
            // Not a sheet, but it behaves as one for VoiceOver.
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(showFullPlayer ? .isModal : [])
            .accessibilityAction(.escape) { showFullPlayer = false }
            .onChange(of: showFullPlayer, initial: true) { _, isOpen in
                guard isOpen else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    if showFullPlayer { isTitleFocused = true }
                }
            }
            .sheet(isPresented: $showSpeedPicker) {
                SpeedPickerSheet(currentSpeed: audioPlayer.playbackSpeed) { speed in
                    audioPlayer.setPlaybackSpeed(speed)
                }
                .adaptiveDetent(.height(400))
            }
            .sheet(isPresented: $showSleepTimer) {
                SleepTimerSheet(
                    currentRemaining: audioPlayer.sleepTimerRemaining,
                    hasChapters: hasChapters,
                    isEndOfChapter: audioPlayer.sleepAtEndOfChapter,
                    onSet: { minutes in
                        audioPlayer.setSleepTimer(minutes: minutes)
                    },
                    onEndOfChapter: {
                        audioPlayer.setSleepTimerEndOfChapter()
                    },
                    onCancel: {
                        audioPlayer.cancelSleepTimer()
                    }
                )
                .adaptiveDetent(.height(450))
            }
            .sheet(isPresented: $showChapters) {
                ChaptersSheet(
                    chapters: audiobook.chapters ?? [],
                    currentChapter: audioPlayer.currentChapter
                ) { chapter in
                    audioPlayer.jumpToChapter(chapter)
                    showChapters = false
                }
            }
            .sheet(isPresented: $showHistory) {
                ListeningHistorySheet(audiobookId: audiobook.id, chapters: audiobook.chapters ?? []) { position in
                    Task {
                        await audioPlayer.seek(to: Double(position))
                    }
                }
                .presentationDetents([.medium, .large])
            }
        } else {
            EmptyStateView(
                icon: "waveform",
                title: "Nothing Playing",
                message: "Select an audiobook to start listening"
            )
        }
    }

    // MARK: - Cover, Texts and Controls

    /// The position and the playback controls are always on the screen. The
    /// cover shrinks to make room for them; where that is not enough, the
    /// texts and the other controls scroll above them.
    ///
    /// Decided by size only: measuring the player to find out would lay it
    /// out twice on every tick of the clock.
    private func content(_ audiobook: Audiobook, height: CGFloat) -> some View {
        let scrolls = typeSize.isAccessibilitySize || height < (typeSize > .large ? 640 : 500)

        return VStack(spacing: 0) {
            if !scrolls { Spacer(minLength: 8) }

            VStack(spacing: 28) {
                if scrolls {
                    ScrollView {
                        VStack(spacing: 28) {
                            errorBanner
                            cover(audiobook, side: typeSize.isAccessibilitySize ? min(160, height * 0.22) : 90)
                            texts(audiobook)
                            secondaryControls
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 8)
                    }
                } else {
                    cover(audiobook, side: 280)
                    texts(audiobook)
                    errorBanner
                }
                progress
                playbackControls
                if !scrolls { secondaryControls }
            }
            .padding(.top, 16)
            .layoutPriority(1)

            // Room below that is given up before the cover has to shrink.
            Color.clear
                .frame(minHeight: scrolls ? 16 : 4, maxHeight: 16)
                .layoutPriority(0.5)
            if !scrolls { Spacer(minLength: 0) }
        }
    }

    /// As large as `side`, or as large as what the rest leaves free.
    private func cover(_ audiobook: Audiobook, side: CGFloat) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { CoverImage(audiobookId: audiobook.id, cornerRadius: 12) }
            .frame(maxWidth: side, maxHeight: side)
            .shadow(color: .black.opacity(0.3), radius: 30, x: 0, y: 15)
            .layoutPriority(-1)
    }

    private func texts(_ audiobook: Audiobook) -> some View {
        VStack(spacing: 6) {
            Text(audiobook.title)
                .font(.sapphoHeadline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($isTitleFocused)
                .foregroundColor(.sapphoTextHigh)
                .multilineTextAlignment(.center)
                .adaptiveLineLimit(2)

            Text(audiobook.author ?? "Unknown Author")
                .font(.sapphoBody)
                .foregroundColor(.sapphoTextMuted)
                .multilineTextAlignment(.center)

            // Series info
            if let series = audiobook.series {
                AdaptiveStack(verticalAlignment: .center, spacing: 4) {
                    Text(series)
                        .multilineTextAlignment(.center)
                    if let pos = audiobook.seriesPosition {
                        Text("#\(formatSeriesPosition(pos))")
                    }
                }
                .spoken(as: SpokenText.join([
                    "Series: \(series)",
                    audiobook.seriesPosition.map { "Book \(SpokenText.seriesNumber($0))" },
                ]))
                .accessibilityAddTraits(.isStaticText)
                .font(.sapphoCaption)
                .foregroundColor(Color.sapphoTextMuted.faint(0.8))
            }

            // Current chapter
            if let title = audioPlayer.currentChapterTitle {
                Text(title)
                    .font(.sapphoCaption)
                    .foregroundColor(.sapphoPrimary)
                    .multilineTextAlignment(.center)
                    .adaptiveLineLimit(1)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 20)
    }

    private var errorBanner: some View {
        PlaybackErrorBanner()
            .padding(.horizontal, 20)
    }

    private var progress: some View {
        VStack(spacing: 8) {
            if showChapterProgress, let chapter = audioPlayer.currentChapter {
                // Chapter-scoped progress
                let chapterStart = chapter.startTime
                let knownDuration = chapter.duration ?? (audioPlayer.duration - chapterStart)
                let chapterDuration = max(knownDuration, 1)
                let chapterPosition = max(0, audioPlayer.position - chapterStart)
                let progressPercent = isSeeking
                    ? seekPosition / chapterDuration
                    : min(1, chapterPosition / chapterDuration)

                PlayerProgressBar(
                    progressPercent: progressPercent,
                    isPlaying: audioPlayer.isPlaying,
                    gradientPhase: gradientPhase
                ) { percent in
                    isSeeking = true
                    seekPosition = percent * chapterDuration
                } onSeekEnd: { percent in
                    let target = chapterStart + percent * chapterDuration
                    Task { await audioPlayer.seek(to: target) }
                    isSeeking = false
                }
                .playbackPositionAccessibility(
                    label: "Chapter position",
                    position: (audioPlayer.steppedPosition ?? audioPlayer.position) - chapterStart,
                    duration: knownDuration
                ) { forward in
                    audioPlayer.stepPosition(forward: forward, start: chapterStart, length: knownDuration)
                }

                HStack {
                    Text(formatTime(chapterPosition))
                        .accessibilityHidden(true)
                    Spacer()
                    Text("-" + formatTime(max(0, chapterDuration - chapterPosition)))
                        .accessibilityHidden(true)
                }
                .font(.sapphoSmall)
                .foregroundColor(.sapphoTextMuted)
            } else {
                // Full book progress
                let progressPercent = isSeeking
                    ? (audioPlayer.duration > 0 ? seekPosition / audioPlayer.duration : 0)
                    : (audioPlayer.duration > 0 ? audioPlayer.position / audioPlayer.duration : 0)

                PlayerProgressBar(
                    progressPercent: progressPercent,
                    isPlaying: audioPlayer.isPlaying,
                    gradientPhase: gradientPhase
                ) { percent in
                    isSeeking = true
                    seekPosition = percent * max(audioPlayer.duration, 1)
                } onSeekEnd: { percent in
                    let target = percent * max(audioPlayer.duration, 1)
                    Task { await audioPlayer.seek(to: target) }
                    isSeeking = false
                }
                .playbackPositionAccessibility(
                    label: "Playback position",
                    position: audioPlayer.steppedPosition ?? audioPlayer.position,
                    duration: audioPlayer.duration
                ) { forward in
                    audioPlayer.stepPosition(forward: forward, length: audioPlayer.duration)
                }

                HStack {
                    Text(formatTime(audioPlayer.position))
                        .accessibilityHidden(true)
                    Spacer()
                    Text("-" + formatTime(audioPlayer.duration - audioPlayer.position))
                        .accessibilityHidden(true)
                }
                .font(.sapphoSmall)
                .foregroundColor(.sapphoTextMuted)
            }
        }
        .padding(.horizontal, 20)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 2.0).repeatForever(autoreverses: false)) {
                gradientPhase = 1.0
            }
        }
    }

    private var playbackControls: some View {
        HStack(spacing: 0) {
            Spacer()

            // Previous chapter
            Button {
                jumpToPreviousChapter()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.sapphoIconMedium)
                    .foregroundColor(hasChapters ? .sapphoTextHigh : Color.sapphoDisabled)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .disabled(!hasChapters)
            .frame(width: 48, height: 48)
            .accessibilityLabel("Previous chapter")
            .accessibilityHint(hasChapters ? "" : "No chapters available")

            Spacer()

            // Skip backward (uses the user's configured interval,
            // matching the lock-screen remote commands)
            Button {
                audioPlayer.skipBackward(seconds: TimeInterval(skipBackwardSeconds))
            } label: {
                Image(systemName: skipBackwardIcon)
                    .font(.sapphoIconLarge)
                    .foregroundColor(.sapphoTextHigh)
                    .frame(width: 52, height: 52)
                    .contentShape(Rectangle())
            }
            .frame(width: 52)
            .accessibilityLabel("Skip back \(skipBackwardSeconds) seconds")

            Spacer()

            // Play/Pause
            Button {
                audioPlayer.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(audioPlayer.isPlaying
                            ? Color.sapphoPauseFill
                            : Color.sapphoPlayFill)
                        .frame(width: 72, height: 72)
                    Image(systemName: audioPlayer.isPlaying ? "pause.fill" : "play.fill")
                        .font(.sapphoPlayerPlayButton)
                        .foregroundColor(.white)
                }
                .scaleEffect(audioPlayer.isPlaying && isPulsing ? 1.08 : 1.0)
                .opacity(audioPlayer.isPlaying && isPulsing ? 0.85 : 1.0)
            }
            .onChange(of: audioPlayer.isPlaying) { _, playing in
                if playing {
                    startPulsing()
                } else {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        isPulsing = false
                    }
                }
            }
            .onAppear {
                if audioPlayer.isPlaying { startPulsing() }
            }
            .accessibilityLabel(audioPlayer.isPlaying ? "Pause" : "Play")
            .accessibilityValue(audioPlayer.isPlaying ? "Playing" : "Paused")
            .accessibilityAddTraits(audioPlayer.isPlaying ? [] : .startsMediaSession)

            Spacer()

            // Skip forward (uses the user's configured interval,
            // matching the lock-screen remote commands)
            Button {
                audioPlayer.skipForward(seconds: TimeInterval(skipForwardSeconds))
            } label: {
                Image(systemName: skipForwardIcon)
                    .font(.sapphoIconLarge)
                    .foregroundColor(.sapphoTextHigh)
                    .frame(width: 52, height: 52)
                    .contentShape(Rectangle())
            }
            .frame(width: 52)
            .accessibilityLabel("Skip forward \(skipForwardSeconds) seconds")

            Spacer()

            // Next chapter
            Button {
                jumpToNextChapter()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.sapphoIconMedium)
                    .foregroundColor(hasChapters ? .sapphoTextHigh : Color.sapphoDisabled)
                    .frame(width: 48, height: 48)
                    .contentShape(Rectangle())
            }
            .disabled(!hasChapters)
            .frame(width: 48, height: 48)
            .accessibilityLabel("Next chapter")
            .accessibilityHint(hasChapters ? "" : "No chapters available")

            Spacer()
        }
    }

    /// Matches Android: Chapters | Speed | Sleep
    private var secondaryControls: some View {
        secondaryLayout {
            // Chapters (always visible, disabled if no chapters)
            Button {
                showChapters = true
            } label: {
                AdaptiveControlLabel {
                    Image(systemName: "list.bullet")
                        .font(.sapphoIconSmall)
                        .foregroundColor(hasChapters ? .sapphoPrimary : Color.sapphoDisabled)
                    Text("Chapters")
                        .font(.sapphoSmall)
                        .foregroundColor(hasChapters ? .sapphoTextHigh : Color.sapphoDisabled)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasChapters)
            .accessibilityLabel("Chapters")
            .accessibilityValue(audioPlayer.currentChapterTitle ?? "No chapter selected")
            .accessibilityHint(hasChapters ? "" : "No chapters available")

            // Speed
            Button {
                showSpeedPicker = true
            } label: {
                AdaptiveControlLabel {
                    Image(systemName: "speedometer")
                        .font(.sapphoIconSmall)
                        .foregroundColor(.sapphoSecondary)
                    Text(PlaybackSpeeds.label(audioPlayer.playbackSpeed))
                        .font(.sapphoSmall)
                        .foregroundColor(.sapphoTextHigh)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Playback speed")
            .accessibilityValue(SpokenText.speed(audioPlayer.playbackSpeed))
            .accessibilityAdjustableAction { direction in
                if let speed = PlaybackSpeeds.next(after: audioPlayer.playbackSpeed, faster: direction == .increment) {
                    audioPlayer.setPlaybackSpeed(speed)
                }
            }

            // Sleep Timer
            Button {
                showSleepTimer = true
            } label: {
                AdaptiveControlLabel {
                    if audioPlayer.sleepAtEndOfChapter {
                        Image(systemName: "moon.zzz.fill")
                            .font(.sapphoIconSmall)
                            .foregroundColor(.sapphoWarning)
                        Text("Chapter")
                            .font(.sapphoSmall)
                            .foregroundColor(.sapphoWarning)
                    } else if let remaining = audioPlayer.sleepTimerRemaining, remaining > 0 {
                        Image(systemName: "moon.zzz.fill")
                            .font(.sapphoIconSmall)
                            .foregroundColor(.sapphoWarning)
                        Text(formatTime(remaining))
                            .font(.sapphoSmall)
                            .foregroundColor(.sapphoWarning)
                    } else {
                        Image(systemName: "moon.zzz")
                            .font(.sapphoIconSmall)
                            .foregroundColor(.sapphoWarning)
                        Text("Off")
                            .font(.sapphoSmall)
                            .foregroundColor(.sapphoTextHigh)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sleep timer")
            .accessibilityValue(SpokenText.sleepTimer(
                remaining: audioPlayer.sleepTimerRemaining,
                atEndOfChapter: audioPlayer.sleepAtEndOfChapter
            ))

            // History
            Button {
                showHistory = true
            } label: {
                AdaptiveControlLabel {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.sapphoIconSmall)
                        .foregroundColor(.sapphoTeal)
                    Text("History")
                        .font(.sapphoSmall)
                        .foregroundColor(.sapphoTeal)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Listening history")
        }
        .padding(.top, 8)
    }

    /// Four next to each other, or one below the other for very large text.
    private var secondaryLayout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 0))
            : AnyLayout(HStackLayout(spacing: 0))
    }

    private func startPulsing() {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 3.0).repeatForever(autoreverses: true)) {
            isPulsing = true
        }
    }

    // MARK: - Chapter Navigation

    private var hasChapters: Bool {
        guard let chapters = audioPlayer.currentAudiobook?.chapters else { return false }
        return !chapters.isEmpty
    }

    private func jumpToPreviousChapter() {
        guard let chapters = audioPlayer.currentAudiobook?.chapters,
              let current = audioPlayer.currentChapter,
              let currentIndex = chapters.firstIndex(where: { $0.id == current.id }),
              currentIndex > 0 else { return }
        audioPlayer.jumpToChapter(chapters[currentIndex - 1])
    }

    private func jumpToNextChapter() {
        guard let chapters = audioPlayer.currentAudiobook?.chapters,
              let current = audioPlayer.currentChapter,
              let currentIndex = chapters.firstIndex(where: { $0.id == current.id }),
              currentIndex < chapters.count - 1 else { return }
        audioPlayer.jumpToChapter(chapters[currentIndex + 1])
    }

    // MARK: - Formatting

    private func formatSeriesPosition(_ position: Float) -> String {
        if position == floor(position) {
            return String(format: "%.0f", position)
        }
        return String(format: "%.1f", position)
    }

    private var skipBackwardIcon: String {
        let validSeconds = [5, 10, 15, 30, 45, 60, 75, 90]
        let seconds = validSeconds.contains(skipBackwardSeconds) ? skipBackwardSeconds : 15
        return "gobackward.\(seconds)"
    }

    private var skipForwardIcon: String {
        let validSeconds = [5, 10, 15, 30, 45, 60, 75, 90]
        let seconds = validSeconds.contains(skipForwardSeconds) ? skipForwardSeconds : 30
        return "goforward.\(seconds)"
    }
}

// MARK: - AirPlay Button
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let routePickerView = AVRoutePickerView()
        routePickerView.tintColor = UIColor(Color.sapphoTextHigh)
        routePickerView.activeTintColor = UIColor(Color.sapphoPrimary)
        return routePickerView
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

// MARK: - Speed Picker Sheet
struct SpeedPickerSheet: View {
    let currentSpeed: Float
    let onSelect: (Float) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var speed: Float

    init(currentSpeed: Float, onSelect: @escaping (Float) -> Void) {
        self.currentSpeed = currentSpeed
        self.onSelect = onSelect
        self._speed = State(initialValue: currentSpeed)
    }

    var body: some View {
        ScrollIfNeeded { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.sapphoBackground)
    }

    private var content: some View {
        VStack(spacing: 20) {
            // Handle
            Capsule()
                .fill(Color.sapphoTextMuted.opacity(0.4))
                .frame(width: 36, height: 5)
                .padding(.top, 10)
                .accessibilityHidden(true)

            Text("Playback Speed")
                .font(.sapphoHeadline)
                .accessibilityAddTraits(.isHeader)
                .foregroundColor(.sapphoTextHigh)

            // Current speed display
            Text(PlaybackSpeeds.label(speed))
                .font(.sapphoPlayerSpeed)
                .foregroundColor(.sapphoTextHigh)
                .contentTransition(.numericText())
                .accessibilityLabel("Current speed: \(SpokenText.speed(speed))")

            // Preset speed buttons
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 2 : 5), spacing: 8) {
                ForEach(PlaybackSpeeds.presets, id: \.self) { preset in
                    Button {
                        speed = preset
                        onSelect(preset)
                    } label: {
                        Text(PlaybackSpeeds.label(preset))
                            .font(.sapphoCaptionSemibold)
                            .foregroundColor(abs(speed - preset) < 0.01 ? .white : .sapphoTextHigh)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(abs(speed - preset) < 0.01 ? Color.sapphoPrimaryFill : Color.sapphoSurfaceElevated)
                            )
                            .growTapArea(4, 4)
                    }
                    .trimTapArea(4, 4)
                    .accessibilityLabel(SpokenText.speed(preset))
                    .accessibilityAddTraits(abs(speed - preset) < 0.01 ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)

            // Fine-tune slider
            VStack(spacing: 8) {
                Slider(
                    value: $speed,
                    in: 0.5...3.0,
                    step: 0.1
                ) {
                    Text("Speed")
                } onEditingChanged: { editing in
                    if !editing {
                        onSelect(speed)
                    }
                }
                .tint(.sapphoPrimary)
                .accessibilityValue(SpokenText.speed(speed))
                .padding(.horizontal, 16)
                .onChange(of: speed) { _, newSpeed in
                    onSelect(newSpeed)
                }

                HStack {
                    Text("0.5x")
                    Spacer()
                    Text("3x")
                }
                .font(.sapphoSmall)
                .foregroundColor(.sapphoTextMuted)
                .padding(.horizontal, 16)
                .accessibilityHidden(true)
            }

            Spacer()
        }
    }
}

// MARK: - Sleep Timer Sheet
struct SleepTimerSheet: View {
    let currentRemaining: TimeInterval?
    let hasChapters: Bool
    let isEndOfChapter: Bool
    let onSet: (Int) -> Void
    let onEndOfChapter: () -> Void
    let onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var customMinutes: String = ""
    @FocusState private var customFieldFocused: Bool

    private let options = [5, 10, 15, 30, 45, 60, 90, 120]

    var body: some View {
        if typeSize.isAccessibilitySize {
            // Everything scrolls: the texts above the choices are too tall.
            ScrollView {
                VStack(spacing: 20) {
                    header
                    choices
                }
            }
            .background(Color.sapphoBackground)
        } else {
            VStack(spacing: 20) {
                header
                ScrollView { choices }
            }
            .background(Color.sapphoBackground)
        }
    }

    @ViewBuilder
    private var header: some View {
        // Handle
        Capsule()
            .fill(Color.sapphoTextMuted.opacity(0.4))
            .frame(width: 36, height: 5)
            .padding(.top, 10)
            .accessibilityHidden(true)

        Text("Sleep Timer")
            .font(.sapphoHeadline)
            .accessibilityAddTraits(.isHeader)
            .foregroundColor(.sapphoTextHigh)

        if let remaining = currentRemaining, remaining > 0 {
            // Active timer display
            VStack(spacing: 8) {
                Text(formatTime(remaining))
                    .font(.sapphoPlayerTimerDisplay)
                    .foregroundColor(.sapphoWarning)
                Text("remaining")
                    .font(.sapphoCaption)
                    .foregroundColor(.sapphoTextMuted)
            }
            .spoken(as: SpokenText.sleepTimer(remaining: remaining, atEndOfChapter: false))

            Button {
                onCancel()
                dismiss()
            } label: {
                Text("Cancel Timer")
                    .font(.sapphoSubheadline)
                    .fontWeight(.medium)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .adaptiveHeight(44)
                    .background(Color.sapphoSurface)
                    .cornerRadius(8)
            }
            .padding(.horizontal, 16)
        } else if isEndOfChapter {
            // End of chapter active
            VStack(spacing: 8) {
                Image(systemName: "moon.zzz.fill")
                    .font(.sapphoIconHuge)
                    .foregroundColor(.sapphoWarning)
                Text("End of chapter")
                    .font(.sapphoPlayerTimerLabel)
                    .foregroundColor(.sapphoWarning)
            }
            .spoken(as: "Stops at the end of the chapter")

            Button {
                onCancel()
                dismiss()
            } label: {
                Text("Cancel Timer")
                    .font(.sapphoSubheadline)
                    .fontWeight(.medium)
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .adaptiveHeight(44)
                    .background(Color.sapphoSurface)
                    .cornerRadius(8)
            }
            .padding(.horizontal, 16)
        }
    }

    private var choices: some View {
        VStack(spacing: 10) {
            // End of chapter option
            if hasChapters {
                Button {
                    onEndOfChapter()
                    dismiss()
                } label: {
                    HStack {
                        Image(systemName: "bookmark.fill")
                            .foregroundColor(.sapphoWarning)
                        Text("End of chapter")
                            .foregroundColor(.sapphoTextHigh)
                        Spacer()
                        if isEndOfChapter {
                            Image(systemName: "checkmark")
                                .foregroundColor(.sapphoWarning)
                        }
                    }
                    .font(.sapphoBody)
                    .padding(.horizontal, 16)
                    .adaptiveHeight(44)
                    .background(isEndOfChapter ? Color.sapphoWarning.opacity(0.15) : Color.sapphoSurface)
                    .cornerRadius(8)
                }
                .accessibilityLabel("End of chapter")
                .accessibilityAddTraits(isEndOfChapter ? .isSelected : [])
            }

            // Preset options
            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 140 : 72))], spacing: 10) {
                ForEach(options, id: \.self) { minutes in
                    Button {
                        onSet(minutes)
                        dismiss()
                    } label: {
                        Text(minutes >= 60 ? "\(minutes / 60)h\(minutes % 60 > 0 ? " \(minutes % 60)m" : "")" : "\(minutes) min")
                            .font(.sapphoCaption)
                            .fontWeight(.medium)
                            .foregroundColor(.sapphoTextHigh)
                            .frame(maxWidth: .infinity)
                            .adaptiveHeight(40)
                            .background(Color.sapphoSurface)
                            .cornerRadius(8)
                            .growTapArea(4, 4)
                    }
                    .trimTapArea(4, 4)
                    .accessibilityLabel(SpokenText.duration(minutes * 60))
                }
            }

            // Custom timer
            HStack(spacing: 10) {
                TextField("Custom", text: $customMinutes)
                    .keyboardType(.numberPad)
                    .font(.sapphoBody)
                    .foregroundColor(.sapphoTextHigh)
                    .padding(.horizontal, 12)
                    .adaptiveHeight(40)
                    .background(Color.sapphoSurface)
                    .cornerRadius(8)
                    .focused($customFieldFocused)
                    .contentShape(Rectangle().inset(by: -2))
                    .onTapGesture { customFieldFocused = true }
                    .accessibilityLabel("Custom time in minutes")

                Button {
                    if let mins = Int(customMinutes), mins > 0 {
                        onSet(mins)
                        dismiss()
                    }
                } label: {
                    Text("Set")
                        .font(.sapphoBody)
                        .fontWeight(.medium)
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .adaptiveHeight(40)
                        .background(customMinutes.isEmpty ? Color.sapphoSurface : Color.sapphoPrimaryFill)
                        .cornerRadius(8)
                        .growTapArea(0, 2)
                }
                .trimTapArea(0, 2)
                .accessibilityLabel("Set sleep timer")
                .disabled(Int(customMinutes) == nil || Int(customMinutes)! <= 0)
            }
        }
        .padding(.horizontal, 16)
    }
}

// MARK: - Chapters Sheet
struct ChaptersSheet: View {
    let chapters: [Chapter]
    let currentChapter: Chapter?
    let onSelect: (Chapter) -> Void

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(chapters) { chapter in
                    let isCurrent = chapter.id == currentChapter?.id
                    Button {
                        onSelect(chapter)
                    } label: {
                        HStack {
                            if isCurrent {
                                Image(systemName: "speaker.wave.2.fill")
                                    .font(.sapphoIconMini)
                                    .foregroundColor(.sapphoPrimary)
                                    .accessibilityHidden(true)
                            }

                            Text(chapters.title(of: chapter))
                                .font(.sapphoBody)
                                .foregroundColor(isCurrent ? .sapphoPrimary : .sapphoTextHigh)
                                .adaptiveLineLimit(2)

                            Spacer()

                            if let duration = chapter.duration {
                                Text(formatDuration(Int(duration)))
                                    .font(.sapphoSmall)
                                    .foregroundColor(.sapphoTextMuted)
                            }
                        }
                    }
                    .listRowBackground(
                        isCurrent
                            ? Color.sapphoPrimary.opacity(0.12)
                            : Color.sapphoSurface
                    )
                    .id(chapter.id)
                    .accessibilityLabel(SpokenText.chapter(
                        title: chapters.title(of: chapter),
                        duration: chapter.duration
                    ))
                    .accessibilityValue(isCurrent ? "Current chapter" : "")
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                    .accessibilityHint("Plays this chapter")
                }
                .listStyle(.plain)
                .background(Color.sapphoBackground)
                .navigationTitle("Chapters")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Color.sapphoBackground, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .onAppear {
                    if let currentId = currentChapter?.id {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            withAnimation {
                                proxy.scrollTo(currentId, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

}

/// Symbol above text, or next to it when the controls are stacked.
private struct AdaptiveControlLabel<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: Content

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(HStackLayout(spacing: 12))
            : AnyLayout(VStackLayout(spacing: 6))
        layout { content }
    }
}

// MARK: - Playing Animation Bars
struct PlayingAnimationBars: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 3) {
                bar(time: time, speed: 5.0, minHeight: 3, maxHeight: 12, offset: 0)
                bar(time: time, speed: 4.0, minHeight: 3, maxHeight: 7, offset: 0.3)
                bar(time: time, speed: 5.5, minHeight: 3, maxHeight: 10, offset: 0.6)
            }
        }
        .frame(height: 12)
    }

    private func bar(time: Double, speed: Double, minHeight: CGFloat, maxHeight: CGFloat, offset: Double) -> some View {
        let wave = (sin((time + offset) * speed) + 1) / 2
        let height = minHeight + CGFloat(wave) * (maxHeight - minHeight)
        return RoundedRectangle(cornerRadius: 2)
            .fill(Color.sapphoPrimaryLight)
            .frame(width: 3, height: height)
    }
}

// MARK: - Player Progress Bar
struct PlayerProgressBar: View {
    let progressPercent: Double
    let isPlaying: Bool
    let gradientPhase: CGFloat
    let onSeekChanged: (Double) -> Void
    let onSeekEnd: (Double) -> Void

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let progressWidth = width * max(0, min(1, progressPercent))

            ZStack(alignment: .leading) {
                // Track
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.sapphoTrack)
                    .frame(height: 4)

                // Animated gradient fill
                RoundedRectangle(cornerRadius: 2)
                    .fill(
                        isPlaying
                            ? LinearGradient(
                                colors: [
                                    Color.sapphoPrimaryLight,
                                    Color.sapphoPlayingGreen,
                                    Color.sapphoPrimaryLight
                                ],
                                startPoint: UnitPoint(x: gradientPhase - 0.5, y: 0.5),
                                endPoint: UnitPoint(x: gradientPhase + 0.5, y: 0.5)
                            )
                            : LinearGradient(
                                colors: [Color.sapphoPrimaryLight],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                    )
                    .frame(width: progressWidth, height: 4)

                // Glowing thumb
                if progressPercent > 0 {
                    Circle()
                        .fill(isPlaying ? Color.sapphoPlayingGreen : Color.sapphoPrimaryLight)
                        .frame(width: 14, height: 14)
                        .shadow(color: (isPlaying ? Color.sapphoPlayingGreen : Color.sapphoPrimaryLight).opacity(0.6), radius: isPlaying ? 8 : 2)
                        .offset(x: progressWidth - 7)
                }
            }
            .frame(height: 14)
            .contentShape(Rectangle().inset(by: -10))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let percent = max(0, min(1, value.location.x / width))
                        onSeekChanged(percent)
                    }
                    .onEnded { value in
                        let percent = max(0, min(1, value.location.x / width))
                        onSeekEnd(percent)
                    }
            )
        }
        .frame(height: 14)
    }
}

#Preview {
    PlayerView(showFullPlayer: .constant(true))
        .environment(AuthRepository())
        .environment(AudioPlayerService())
}
