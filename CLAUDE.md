# CLAUDE.md

This file provides guidance to Claude Code when working with code in this repository.

## Project Overview

Sappho iOS is a native Swift/SwiftUI iOS app for the Sappho audiobook server. It provides feature parity with the Android app (sapphoapp), including:

- Authentication with dynamic server URL
- Library browsing (all, series, authors, genres, collections)
- Audio playback with background audio support
- Progress sync with server
- Offline downloads
- AirPlay and CarPlay support
- Sleep timer, playback speed control
- Lock screen / Now Playing controls

**Tech Stack:**
- Swift 5.9+ / SwiftUI
- iOS 17.0+ minimum
- AVFoundation for audio playback
- URLSession for networking
- Keychain for token storage (server URL and user info live in UserDefaults by design)

## Build Commands

### Generate Xcode Project

```bash
# Generate/regenerate the Xcode project
xcodegen generate
```

### Building

```bash
# Build for simulator
xcodebuild -scheme Sappho -destination 'platform=iOS Simulator,name=iPhone 17' build

# Build for device (requires signing)
xcodebuild -scheme Sappho -destination 'generic/platform=iOS' build
```

### Running on Device/Simulator

Open `Sappho.xcodeproj` in Xcode and press Run, or:

```bash
# Run on simulator
xcodebuild -scheme Sappho -destination 'platform=iOS Simulator,name=iPhone 17' build
xcrun simctl boot "iPhone 17"
xcrun simctl install booted build/Debug-iphonesimulator/Sappho.app
xcrun simctl launch booted com.sappho.audiobook
```

Note: the bundle id is `com.sappho.audiobook` (singular) — it is the shipped
App Store id and immutable.

### Testing

```bash
# Run unit tests
xcodebuild test -scheme Sappho -destination 'platform=iOS Simulator,name=iPhone 17'
```

## Architecture Overview

### Project Structure

```
Sappho/
├── App/                    # App entry point, AppDelegate, RootView, ServiceLocator
├── CarPlay/               # CarPlay scene delegate, content provider
├── Data/
│   ├── Remote/            # SapphoAPI (URLSession)
│   └── Repository/        # AuthRepository (Keychain + UserDefaults)
├── Domain/Model/          # Data models (Audiobook, User, etc.)
├── Presentation/
│   ├── Login/
│   ├── Home/
│   ├── Library/
│   ├── Detail/
│   ├── Player/
│   ├── Search/
│   ├── Profile/
│   ├── Notifications/
│   └── Components/        # Shared UI, Theme, TimeFormatting
└── Service/
    ├── AudioPlayerService.swift
    ├── DownloadManager.swift
    └── NetworkMonitor.swift
```

### Key Components

**AuthRepository** - Stores credentials:
- Access + refresh tokens (JWT) in Keychain (secure)
- Server URL and user info in UserDefaults — this is BY DESIGN, so login
  state survives Keychain corruption; do not "fix" it by moving to Keychain

**SapphoAPI** - URLSession-based API client:
- All endpoints match the Android app's SapphoApi.kt
- Uses async/await
- Token automatically injected via Authorization header
- Snake_case JSON fields mapped via CodingKeys

**AudioPlayerService** - AVFoundation audio player:
- Background audio via AVAudioSession
- Lock screen controls via MPRemoteCommandCenter
- Progress syncs every 20 seconds (matching Android)
- Failed syncs queue in `ProgressStore`, scoped to the account (server + user id).
  The queue goes out when the app opens, the network returns or another sync got
  through. Logout (`prepareForLogout()`) sends the final position, then clears it.
- More than one device (`PlacePolicy`, the same model as the Android app): the store
  remembers the place the server was last known to have. The listener went on
  elsewhere only if the server has another place than that; clocks are not compared
  (a copy's `updated_at` only picks where to begin until the server has answered).
- Play from a list, and play or a skip after more than 30 s paused, raise a
  `placeQuestion`. It is asked at once, with every sync until there is an answer, and
  when the network returns; while it is open nothing is sent without asking first.
  Somebody who has listened for more than a moment is never moved back, and forward not
  before they pause.
- `seek(to:)` is a place somebody picked and always counts; the player's own moves use
  `move(to:)`. A paused player sends nothing unless it is moved.
- Requests about places go out one by one (`inOrder`); only the newest per book is sent
- Clearing and finishing save 0 as the newest local place (`startOver`); a finish the
  server was not told about waits in the queue (`PendingFinishPolicy`)
- End of audio marks the book finished only within 60 s of the known duration
  (`PlaybackCompletionPolicy`); an early end keeps the position and shows an error.
- Never auto-resumes on route changes; interruption end resumes only if
  `.shouldResume` AND it was playing.
- A book without a stored length takes it from the player item. Until that is known
  `duration` is 0: dragging the bar does nothing, skipping still works (`PositionMath`)
- "Mark as Not Finished" goes through `markNotFinished`, which also moves the local,
  queued and loaded positions off the book's end, or it would be finished again
- Sleep timer support
- Stream choice (`Domain/StreamingPolicy.swift`, unit tested): downloaded → local
  file; cellular / expensive / Low Data Mode → HLS `hls/master.m3u8`; "Data
  saver" setting (`dataSaver`, default off) → HLS `?prefer=low` on any network;
  otherwise progressive `/stream`. MP3 (`file_path` extension, or a 415 seen
  this session) → `/stream`. Decided per player item, so CarPlay uses it too.
- HLS failure: AVPlayer hides the server's status, so the app GETs the master
  itself (`probeHLSMaster`): 404 under a loaded playlist / new `X-File-Version`
  or 401 → reload the master (max 2); 415 or anything else → `/stream` at the
  same position for the rest of that play. Seeks use zero tolerance
  (`SeekPolicy`) so positions match across modes (HLS shares the timeline).

The pure rules live in `Domain/PlaybackPolicy.swift` and `Domain/StreamingPolicy.swift` and are unit tested.

**DownloadManager** - Offline downloads:
- Background URLSession, recreated at launch (and from
  `handleEventsForBackgroundURLSession`); in-flight metadata persisted to `pending.json`
- Rejects non-200/206 responses, error bodies, truncated and too-short files
  (`DownloadValidator`); audits existing files on launch
- Re-downloads when the server's `file_size` changes (replaced or merged file)
- Each account has its own folder (`showDownloads(of:)`, hash of the account key) and
  sees no other; sign-out keeps the files. Files of versions before that lie next to the
  folders; the file `owner` names whose they are (the first account known). A running download ends with its sign-in
- Stores files in Application Support, all named `.m4b`; the player gets the real
  type from the first bytes (`DownloadedFileType`)
- Player checks for local files first

**HomeFeedStore** (`Domain/HomeFeed.swift`) - Home feed shared by the phone and CarPlay:
- Four sections load in parallel, each with its own 12 s deadline, and publish as
  each answers; a failed section keeps its last books and is marked failed
- Last good feed saved per account (Application Support/HomeFeed), so both
  screens open with it; cleared on logout
- CarPlay Home is built from it + downloads + current book with no network wait
  (`CarPlayHomeLayout`, unit tested): the phone's rows in the phone's order, each
  a `CPListImageRowItem` of covers (tap a cover to play, the title for the list);
  covers are `?width=300` (shelves) / `?width=120` (list rows) via
  `CoverThumbnailLoader` (3 at a time, shared `ImageCache`)
- CarPlay search is Siri: `CPSearchTemplate` is navigation-only, so Home and
  Library have no search row (an Ask Siri row was dropped as clutter); "play X"
  goes through the car's Siri button. `PlayMediaIntentHandler` (in-app, no Intents
  extension; AppDelegate `handlerFor`/`handle`) resolves "play X" with
  `VoiceSearch` (unit tested) over a server search plus the downloads
- CarPlay taps start playback immediately (`CarPlayPlaybackStarter`); the
  server copy of the book is fetched afterwards (`refreshAfterImmediateStart`)

**Two-step sign-in:** `login` throws `LoginCodeRequired` with a token that is good for
5 minutes; `LoginView` then shows the code form and calls `verifyLoginCode` (app code or
backup code). 400 = wrong code, stay there; 403 = too late, back to the password.
**Sign-out:** `prepareForLogout()` (5 s at most), then `SapphoAPI.signOut()`: clears this
device at once and tells the server afterwards (an expired token is renewed once for that).
Without an answer the ended session waits in the Keychain (`EndedSessionStore`) for the
next start or connection. Covers are removed whenever the account changes.

**Auth semantics:** a 401 is answered with one token refresh, shared by all requests.
Only the server's own refusal of that refresh (401/403 with a JSON `error`,
`AuthFailurePolicy.isRefreshRefused`) clears the session; without a connection, or
with any other answer, the request fails and the session stays. Without a refresh
token the server's 401 clears it. A 403 on a request never does. A 403 with `must_change_password` (or the login response
flag) shows `ChangePasswordRequiredView`. Every request carries `X-Device-Name`
(percent-encoded) and `X-App-Version`.

**Linked servers** (server 0.16+, `Domain/LinkedServerPolicy.swift`, unit tested):
books mirrored from another Sappho server carry `source` (`{id, name}`, nil for
local) and `available` (nil on older servers = available). They use the same ids
and endpoints, so downloads, progress and CarPlay need nothing special.
`SourceTag` shows the server name on cards/rows/detail for remote books only;
unavailable books are dimmed and Play explains why. Admin edit/delete/convert
are hidden for remote books (409 `REMOTE_BOOK_READ_ONLY`). All Books has a
Source filter (`?source=`) shown only when `GET /api/linked-servers/sources` is
non-empty. `REMOTE_*` errors (502/503/404/409) carry `APIError.httpError.code`
and a friendly message, and never clear the session.

**Wrap** (server 0.17.9+, `GET /api/profile/wrap?tz=`; older servers 404 →
nothing shows): a December-only story of the listener's year. `Domain/Model/Wrap.swift`
(lenient decode: outside the window non-admins get no stat keys) and
`Domain/WrapPolicy.swift` (which cards play, entry visibility, per-year banner
dismissal `wrapDismissed.<year>`, copy formatting, cover palette; unit tested in
`WrapTests`). `Presentation/Wrap/`: `WrapViewModel.shared` (loaded by MainView,
which presents the story), Home banner + Profile row shown when
`eligible && (window.open || isAdmin)`, `WrapStoryView` (tap halves, hold to
pause, swipe down/X, 6 s per card, summary shared via `ImageRenderer`).
Debug: launch with `-wrapFixture full|small|long` (add `-wrapFixtureClosed` to
land on Home) for a fixture wrap and generated covers, no server needed.

**Versioning / CI:** see `docs/CI.md`. Versions live in `project.yml` only.

### State Management

Uses Swift's `@Observable` macro (iOS 17+):

```swift
@Observable
class AuthRepository {
    var serverURL: URL?
    var token: String?
    var isAuthenticated: Bool { token != nil }
}

// In views
@Environment(AuthRepository.self) private var authRepository
```

### API Endpoints

All endpoints from the Sappho server, matching Android implementation:

**Auth:** login, verify-mfa, refresh, logout, register
**Library:** audiobooks, recent, in-progress, finished, up-next
**Progress:** GET/POST/DELETE progress, chapters
**Collections:** CRUD, add/remove items
**Wishlist:** `GET/POST/PUT/DELETE /api/wishlist`, `PUT /api/wishlist/order`, `/api/wishlist/items`. One per server, plain lines of text (`WishlistStore`). A 404 from an older server hides it; it is also absent while private for a non-admin. A new line is a notification of type `wishlist_added` in the bell; a tap opens the wishlist above Collections, where it closes to when it is gone
**Favorites:** toggle, list
**Ratings:** get/set/delete
**Profile:** get/update, avatar, stats
**Admin:** users, settings, library scan, backups

### Theme

Dark theme matching Android/web:

```swift
Color.sapphoBackground  // #0A0E1A
Color.sapphoSurface     // #1a1a1a
Color.sapphoPrimary     // #3B82F6
Color.sapphoTextHigh    // #E0E7F1
Color.sapphoTextMuted   // #9ca3af
```

## Development Notes

### Accessibility

- Fonts: `.font(.sapphoBody)` or `.font(.sappho(15))`, never `.system(size:)`; they follow the text size. Rows that need more room at the accessibility sizes use `AdaptiveStack`, `adaptiveLineLimit`, `adaptiveHeight` (`Components/AccessibilitySupport.swift`).
- What VoiceOver says about books, times and states is built in `Domain/SpokenText.swift`. A card or row is one element (`.spoken(as:)`); an icon button has a label, and its state as the value.
- Animations go through `Motion` or check Reduce Motion. Things that appear are said with `VoiceOver.announce`.
- `-uiTestBookshelf` (debug builds) starts the app with a made-up library; `AccessibilityAuditTests` runs Apple's audit on it.

### JSON Snake Case

Server returns snake_case, models use camelCase with CodingKeys:

```swift
struct Audiobook: Codable {
    let coverImage: String?

    enum CodingKeys: String, CodingKey {
        case coverImage = "cover_image"
    }
}
```

### Media URL Authentication

Cover images and streams authenticate via the `Authorization` header (never a
query-string token). AVPlayer sends `AVURLAssetHTTPHeaderFieldsKey` headers on
every HLS request (master, media playlist, init, segments) — verified on iOS 26.
`SapphoAPI` exposes plain URLs plus headers to attach:

```swift
func coverURL(for audiobookId: Int) -> URL? {
    guard let baseURL = authRepository.serverURL else { return nil }
    return baseURL.appendingPathComponent("api/audiobooks/\(audiobookId)/cover")
}

var authHeaders: [String: String] {
    guard let token = authRepository.token else { return [:] }
    return ["Authorization": "Bearer \(token)"]
}
```

### Background Audio

Configured in AppDelegate and Info.plist:
- `AVAudioSession.Category.playback`
- `UIBackgroundModes: audio`

### Notifications on This Phone

A switch in Settings, off at first (`PhoneNotifications`). There is no push
service: a `BGAppRefreshTask` (`com.sappho.audiobook.notifications`) asks the
server for the newest 20 notifications of the bell and shows at most one for
what is new (`NotificationDigest`), so it works with every server version. iOS
decides when it runs, sometimes hours later, and never after the app was closed
in the app switcher. It keeps the account it was turned on for and the newest id
seen; sign-out forgets both. A check stays with the account it started with, and
an expired sign-in never signs anybody out (`SapphoAPI.checkNotifications`).

Work of several requests (uploads, positions that wait for the server, the paged library)
runs in `SapphoAPI.asOneJob`: its requests go out for the person it was started for, or not
at all, and it is cancelled when they are not signed in any more. Playback ends then too.

### Regenerating Project

If you modify project.yml:

```bash
xcodegen generate
```

This regenerates the .xcodeproj from the project.yml spec.

## Common Tasks

### Adding a New Screen

1. Create view in appropriate Presentation/ folder
2. Add navigation link or sheet presentation
3. Wire up API calls and state

### Adding a New API Endpoint

1. Add method to SapphoAPI.swift
2. Add any needed request/response types
3. Use async/await pattern matching existing methods

### Modifying the Theme

Edit `Presentation/Components/Theme.swift` - colors, fonts, and common styles.

## Environment Variables

No build-time env vars required. Server URL is configured at runtime via login screen.

## Dependencies

None. The app has no Swift Package Manager (or other third-party) dependencies —
everything uses native iOS frameworks (SwiftUI, AVFoundation, CarPlay, MediaPlayer,
Network, Security).
