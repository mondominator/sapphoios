import SwiftUI

/// Shows the player's current problem (stream failed, file ended early) with
/// a Retry button. Playback failures used to be invisible: the UI kept saying
/// "playing" at a frozen position. Both players show it, so MainView announces
/// the problem, once.
struct PlaybackErrorBanner: View {
    @Environment(AudioPlayerService.self) private var audioPlayer

    var body: some View {
        if let message = audioPlayer.playbackError {
            AdaptiveStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.sapphoWarning)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.sapphoCaption)
                    .foregroundColor(.sapphoTextHigh)
                    .fixedSize(horizontal: false, vertical: true)
                UsualSizeOnly { Spacer(minLength: 4) }
                Button {
                    audioPlayer.retryPlayback()
                } label: {
                    Text("Retry")
                        .font(.sapphoCaption.bold())
                        .growTapArea(10, 14)
                }
                .trimTapArea(10, 14)
                .foregroundColor(.sapphoPrimaryLight)
                .accessibilityHint("Tries to play the book again")
            }
            .padding(10)
            .background(Color.sapphoSurfaceElevated)
            .cornerRadius(10)
            .accessibilityElement(children: .contain)
        }
    }
}
