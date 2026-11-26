# Implementation plan

**own.audio Books** — a native, open-source audiobook player for iPhone and iPad that plays
from **own.audio** and **Audiobookshelf** servers, side by side. Swift 6, SwiftUI, iOS 18+.
MPL-2.0.

It is the second app in a family that began with own.audio Music (`own-audio/music-ios`), and
it is built in the same shape: the same repository layout, the same rules, the same test and
release scripts. Code that the music app already has — the own.audio API client, the Keychain
server store, address racing, the offline change queue, Now Playing and the sleep timer — is
copied here rather than shared through a package, so each app stays self-contained and can be
built from one checkout. Written 2026-10-15.

## Principles

- **One app, many servers.** The same screens for an own.audio server and an Audiobookshelf
  server; a feature a server lacks is hidden, not broken. own.audio is one server among the
  others here, with extras where its server offers them, never a funnel.
- **A book is not a song.** Speed, chapters, one position per book that follows you between
  devices, a sleep timer that knows where the chapter ends, skip buttons instead of next/previous,
  smart rewind after a pause. The player is built for spoken audio from the start, not adapted
  from the music engine.
- **Local player, server as the brain.** The library lives on the phone (catalogue, covers,
  chapters), downloads play with no network, and what you did offline — positions, finished
  marks, bookmarks — is queued and sent when the server is back.
- **Robust by default.** Automatic connection and quality choices, one visible setting for
  mobile data, a position saved every few seconds and never lost. A player that loses your place
  in a 30-hour book is the worst outcome.
- **Small and native.** No third-party dependencies without a strong reason, server clients
  written by hand, system decoders only (no VLC/FFmpeg — the server transcodes what iOS can't
  play), no cross-platform frameworks. Watch the app size on every release; the music app is
  about 2.6 MB.

## Decisions

1. **AVPlayer, not AVAudioEngine.** The music app decodes with its own Core Audio decoder for
   gapless playback. Books need none of that; they need speed with pitch correction
   (`AVAudioTimePitchAlgorithm.timeDomain`), HTTP range requests, and HLS — Audiobookshelf's
   transcodes are HLS playlists, which AVPlayer plays and AVAudioEngine does not. One
   `AVPlayer` with the book's files as a timeline, loaded one item at a time, is the whole
   engine. This is the `SpokenEngine` of the strategy; `PlayerCore` (Now Playing, sleep timer,
   resume store, file cache) is copied from the music app and extended.
2. **One timeline per book.** A book is a list of files with durations; the engine and every
   screen speak *book time* (milliseconds from the start of the book) and convert to
   (file, offset) only at the edge. Chapters, bookmarks, the scrubber and the sleep timer all
   use book time. own.audio's `Progress` carries both `position_ms` and `file_id +
   file_position_ms`; Audiobookshelf uses whole-book seconds. Both map onto the same model.
3. **Chapters from the file when the server has none.** own.audio does not extract chapters
   from M4B/ID3 yet (narrated books have them, uploaded ones usually don't). AVAsset reads the
   embedded chapter markers of an M4B on the phone — from a download, or over range requests
   from a stream — so the app shows chapters wherever the file carries them. Server chapters win
   when present.
4. **Audiobookshelf media links carry the token in the query**, as the server intends
   (`?token=`), because AVPlayer cannot send a header. Access tokens last one hour and a book
   lasts longer: when an item fails with 401 the engine recreates it at the same position with a
   fresh token. Checked first in B1 (whether a stream that is already open survives expiry).
5. **Progress is written locally first, every time**, then sent. own.audio: `PUT
   /me/progress/book/{id}` with the client clock, or `/sync/push` in a batch when offline.
   Audiobookshelf: a playback session (`/api/items/{id}/play`, `/api/session/{id}/sync`) while
   online so listening stats count; local sessions sent with `/api/session/local-all` after
   offline listening. Bookmarks are online-only on own.audio (not in `/sync/push`) and keyed by
   time on Audiobookshelf; the app queues both the same way and replays them.
6. **Audiobookshelf podcast libraries are hidden.** Podcasts get their own app; this one lists
   only libraries with `mediaType == "book"`.
7. **Copied, not shared.** `OwnAudioKit`, `ServerSupport`, `PlayerCore`, the Keychain server
   store, address racing and the sign-in screens come from `music-ios` as copies. A fix in one
   app is ported by hand to the other; the changelog says when that happens.
8. **Code from own.audio's earlier, closed audiobook app** is used only where its author
   relicenses it under MPL-2.0 for this repository, and only logic that is independent of
   that app's server API: the sleep timer rules, chapter navigation across files, eviction
   policy, resumable range downloads, Siri matching. Nothing branded, nothing tied to v1.

## Layout

- `App/OwnAudioBooks/` — the app (bundle `audio.own.bookplayer`, home screen "own.book").
- `Packages/AudiobookshelfKit/` — Audiobookshelf client, Foundation only.
- `Packages/OwnAudioKit/` — own.audio's API (`/api/v2`), Foundation only; copied from the
  music app and extended with books.
- `Packages/ServerSupport/` — answer cache, offline switch; copied from the music app.
- `Packages/BookLibrary/` — the app's only view of servers: one set of models, the
  `BookSource` interface with capabilities, the two adapters, the server store and addresses.
- `Packages/PlayerEngine/` — `SpokenEngine` (AVPlayer timeline, speed, chapters, skip, smart
  rewind) and `PlayerCore` (Now Playing, sleep timer, resume points, file cache).
- `UITests/` — end-to-end tests against real servers.
- `scripts/` — `test-servers.sh`, `testflight.sh`, `app-store-screenshots.sh`,
  `app-store-upload.swift`, `marketing-screenshots.swift`, copied from the music app.

## What the servers offer

| | own.audio (`/api/v2`, draft until this app ships) | Audiobookshelf 2.37 (verified 2026-10-15) |
|---|---|---|
| Sign-in | `POST /auth/token`: password, refresh (rotating), Apple/Google id token, two-factor, device code; `/.well-known/own-audio` | `POST /login` with `x-return-tokens: true` → 1 h access JWT + 30-day refresh; `POST /auth/refresh` with `x-refresh-token` (rotates); `POST /api/authorize` at launch; OIDC optional |
| Library | `GET /books` (cursor, `contributor_id`, `q`, `sort`); `GET /books/{id}` with `files[]`, `chapters[]`, `series[]`; `/authors`, `/narrators`; snapshot + change feed carry the full records | `GET /api/libraries` (books only), `/items` (page, `sort`, `filter=<group>.<base64>`, `collapseseries`), `/series`, `/authors`, `/narrators`, `/collections`, `/personalized` (home shelves), `/search` |
| Series, collections | On the book only (`series[]` with fractional position); no resource; built client-side | Resources with ids; narrators have no ids |
| Chapters | `chapters[]` in ms across the book; often empty for uploads → read from the file | `media.chapters[]` in whole-book seconds with `start`, `end`, `title` |
| Progress | `GET/PUT /me/progress/book/{id}`: `position_ms` or `file_id + file_position_ms`, `finished`, `at`; **per-device positions** (`devices[]`); `/sync/push` offline | `PATCH /api/me/progress/{id}` (`currentTime`, `isFinished`); sessions `/play` → `/sync` → `/close`; `/local-all` for offline; one position per book, `lastUpdate` |
| Bookmarks | `/me/bookmarks` with id and label; online only | `/api/me/item/{id}/bookmark` with `{time, title}`, keyed by time, no id |
| Favourites | `/me/favourites/book/{id}` | none |
| Media | `POST /playback-info` per **file** (`kind: book_file`): direct link (302 to storage, ranges) or transcode (AAC/MP3, `start_ms` per link, 6 h) | `/api/items/{id}/file/{ino}?token=` with ranges (verified 206); transcode = HLS `/hls/{session}/output.m3u8` from a play session |
| Covers | signed `image` link on the record, `w=` sizes, weekly expiry | `/api/items/{id}/cover?width=` — **no auth needed** (verified) |
| Live changes | `/events` SSE → `/sync/changes` | socket.io; otherwise re-read `/api/me` |
| Household | `/family`, members, invites, visibility `private`/`family` | separate users, no sharing |
| Uploads | `POST /uploads` (size required) → `POST /books` | `POST /api/upload` multipart (upload permission) — later |
| Missing | series/collection resources, book search in `/search`, book edit/delete, bookmarks in `/sync/push`, files and chapters in list pages, narration routes in the open document | favourites, ratings, per-device positions, a change feed |

Verified on 2.37.1 and worth knowing: the `ino` of a track is a string (the earlier Mac client
saw numbers on another version — parse both); filters accept standard and URL-safe base64;
`/api/me` returns every `mediaProgress` and `bookmarks` row, which is the whole progress pull;
`personalized` returns `continue-listening`, `recently-added`, `discover`, `listen-again`,
`newest-authors`; metadata strings can arrive mis-encoded from the server (keep the Mac
client's mojibake repair, applied to display only).

## Phases

- [x] **B0: Repository and skeleton.** Done 2026-10-15. `project.yml` (iOS 18, Swift 6,
  iPhone + iPad, background audio, Sign in with Apple entitlement, no team id), the app target
  with a placeholder root view, the UI test target with a launch test, `ServerSupport`,
  `OwnAudioKit` and `PlayerCore` copied from the music app without their music-only parts
  (playlists, smart playlists, identify, the equalizer, scrobbling) — 55 package tests green;
  the scripts renamed for this app and its servers. The Audiobookshelf write paths checked
  with a throwaway user on 2.37.1: `POST /api/items/{id}/play` answers one `audioTracks` entry
  per file (`contentUrl`, `startOffset`, `duration`, `mimeType`) with `playMethod` 0, or one
  HLS track (`/hls/{session}/output.m3u8`, `playMethod` 2) when transcoding; **a new session
  for the same book closes the open one** (its `sync` then answers 404), so the app holds one
  session per book; `POST /api/session/{id}/sync` and `/close` take `{currentTime,
  timeListened, duration}` and answer the text `OK`, and both move the user's progress;
  `POST /api/session/local-all` takes `{sessions:[…], deviceInfo}` with client ids,
  `playMethod` 3, `startTime`/`currentTime`/`timeListening`, answers per-session
  `{success, progressSynced}` and moves progress; `PATCH /api/me/progress/{id}` and
  `/progress/batch/update` work as described; bookmarks create, patch and delete by `time`;
  socket.io (engine.io 4) accepts `42["auth", <jwt>]` and answers `init`; access tokens last
  3600 s. Still open: whether an open stream survives the token's expiry (an hour-long test,
  in B1).

- [x] **B1: AudiobookshelfKit.** Done 2026-10-15; 27 unit tests on a stubbed session and 7
  live tests against a 2.37.1 server (sign-in, rotation, the library, progress, bookmarks,
  sessions, a transcode). A hand-written client with the same shape as `OwnAudioKit`: `status`,
  sign-in with `x-return-tokens`, a `TokenSession` with single-flight rotating refresh (the
  JWT's `exp` is the expiry; a pre-2.26 token has none and is never refreshed), `authorize`,
  `me`, `signOut`; book libraries only; items paging with sort and URL-safe base64 filters;
  item detail (`expanded=1`, progress included); series, authors, narrators, collections,
  `personalized`, search; progress read, patch, batch and delete; bookmarks by time; play
  sessions (`play`, `sync`, `close`, `local-all`); file, media and cover URLs with the token
  in the query; `Mojibake.repair` for UTF-8 read as Latin-1. Library reads are cached and
  answer offline; search, `me` and sessions are not.

- [x] **B2: BookLibrary.** Done 2026-10-15; 17 unit tests on the mappings, and one live test per
  server kind that drives the whole `BookSource` (sign-in, shelves, books, detail, people,
  series, search, progress, bookmarks, favourites, a plan whose first part answers a range
  request, reports, a smaller stream, clearing) against a 2.37.1 Audiobookshelf and a beta.20
  own.audio. Models in book time (`Book` with `files` as a timeline and `chapters` with ends,
  `Progress` with device positions, `Bookmark`, `Shelf`, `SeriesSummary`, `PlayPlan`,
  `PlaybackReport`), `protocol BookSource` with `Capabilities`, `ChangeFeedCatalogue` and
  `LiveLibraryUpdates`. `AudiobookshelfSource`: lists from the server (a text query goes to its
  search), `personalized` shelves, a series' books through the filtered items list (its own
  record has none, and a row filtered by a series carries that series as one object), bookmarks
  keyed by time, a play session per plan (HLS when a smaller stream is asked for), mojibake
  repaired at the edge. `OwnAudioSource`: the catalogue on the phone from the snapshot and
  change feed (`contributor`, `book`, `favourite.book`, `progress.book`, `bookmark`), browsing,
  series and search over that copy, a signed link per file asked for at once, per-device
  positions from the server with the copy as the fallback offline. `ServerStore` (Keychain, one
  item), `ServerRecord` with kinds `audiobookshelf` and `ownAudio`, `TokenSessions` keeping one
  token session and one catalogue per server across rebuilt sources, address scopes and racing,
  `ServerSetup` for both sign-ins (password, Apple/Google id token, two-factor, demo account).
  `OwnAudioKit` gained the book, progress, bookmark and `playback-info(kind:)` calls.

- [x] **B3: SpokenEngine.** Done 2026-10-15; 44 package tests, among them an engine suite that
  plays an 8-second two-file book through a real `AVPlayer`: periodic and pause reports with
  listened time, a seek across files, chapter buttons, speed at 3×, the end of the book, the
  end-of-chapter stop, smart rewind off, a failed link replaced through `partRefresher`, and a
  failure shown when there is none. `BookTimeline` (parts end to end, locate and position,
  chapters with grace on "previous", skips clamped), `SmartRewind` (0 s under 10 s of pause,
  3 s, 10 s, 20 s, 30 s after an hour), `SpokenBook`, `EmbeddedChapters` (an M4B's chapter
  track read on the device, in the file's own locale, moved to book time), and `SpokenEngine`
  itself: one `AVPlayerItem` at a time with `timeDomain` pitch, rate 0.5–3.0 in 0.05 steps,
  `.spokenAudio` + `.longFormAudio` session, interruptions and unplugged headphones pause, Now
  Playing with skip intervals and chapter next/previous (`PlayerCore` gained `configureSkips`
  and `useSpokenAudioSession`), positions reported every 10 s of listening and on pause, seek,
  chapter, stop, finish and teardown, remembered locally through `ResumeStore`, links refreshed
  before a part whose link is about to run out. Transcoded HLS parts play as any other URL.

- [x] **B4: The app.** Done 2026-10-15; the UI smoke suite (add server, library, detail, play,
  skip, speed, bookmark, chapters, sleep timer, pause, progress shown, reset) and the
  wrong-password test pass against a 2.37.1 Audiobookshelf and the own.audio demo, the launch
  test on every build. `AppModel` (servers in the Keychain, address racing, own.audio
  catalogues synced and kept between launches, positions written to disk before they are sent
  and flushed at launch, on foreground and on every network change, a reset that stops the
  engine without reporting and drops what was queued), onboarding and Add Server (the address
  tried as own.audio, then Audiobookshelf; https then http; two-factor sheet; the demo),
  Servers (select, check, rename, sign in again, Audiobookshelf library picker, remove), Home
  (the server's shelves), Library (grid/list, sort, filters, series, authors, narrators,
  collections where offered, paged), book detail (chapters, files, bookmarks; play/resume;
  mark finished; reset), Search, the player (book bar with time left at the current speed,
  chapter scrubber, skips, chapter buttons, speed, sleep timer with end of chapter and book,
  chapters, bookmarks), the mini player, Settings (skip intervals, default speed, smart
  rewind, mobile data). Known: titles mis-encoded on the server as Latin-1-read Windows-1250
  ("èást" for "část") are shown as the server has them; the repair covers UTF-8 misreads only.

- [x] **B4b: The look.** Done 2026-10-15; the smoke suite passes on the restyled screens, checked
  by eye from its screenshots. The design of own.audio's audiobook app, as its design system has
  it: the audiobook brown as the accent (`#7A4A2B`, `#D7A97C` in the dark), Apple-like
  neutrals (`#F7F7F8` / `#0C0C0E` alternate backgrounds, `#6E6E73` / `#98989D` muted), the
  4/8/12/16/24/32 spacing scale, radius 12 for cards and covers, 16 for the mini player, 28 for
  sheet tops, no shadows — depth from materials. Cards with the favourite, family and download
  badges in the corners and a progress bar below; Home with a greeting and 140-pt rails; a
  list with 56-pt covers; the detail's 120-pt cover beside a bold title, a capsule Play button
  whose fill is the progress, metadata rows with symbols; the player's 260-pt cover, muted book
  bar over the accent chapter slider, 64-pt play glyph, step buttons, labelled bottom tools;
  the mini player on material. The welcome screen with the own.audio mark, the rotating
  wordmark and the hero artwork. **One app icon** (done 2026-10-15, `Design/`): the music
  app's construction — the five family figures in their colours — with a closed book in brown
  in the centre, rendered by `scripts/render-icons.mjs`; the same artwork as `AppLogo`.
- [x] **B4c: English and Czech.** Done 2026-10-15; 199 keys with Czech, `CzechScreensTests`
  passes against Audiobookshelf. Every string through the String Catalog
  (`Localizable.xcstrings`, `InfoPlist.xcstrings`): English as the source, Czech complete, one
  Czech term per concept as the other own.audio apps use them (kapitola, záložka, rychlost,
  časovač spánku, knihovna, série, vypravěč…). Plurals as CLDR categories. No string left in
  code outside `String(localized:)` or a SwiftUI literal; brand names as `verbatim`. Checked
  by running the UI suite in Czech.
- [x] **B5: Sign-in with Apple and Google, two-factor, sessions (own.audio).** Done
  2026-10-15; kit tests for the sessions calls, the live own.audio tests see this device among
  the sessions, the UI suite's Devices test opens the list with this device first. The Apple
  and Google buttons from the music app (AuthenticationServices; Google through
  `ASWebAuthenticationSession` with PKCE, no SDK), shown by `ProviderButtons` only once the
  typed address answers as an own.audio server that lists the provider — never for
  Audiobookshelf; on the welcome screen, Add Server and Sign In Again. Two-factor as before.
  Devices under Settings for own.audio: sign one out, or everywhere. **Not yet usable end to
  end:** the Google iOS OAuth client for this bundle id does not exist yet (the button stays
  hidden until its id is in `GoogleSignInButton.clientID`), and no test server lists a
  provider, so the buttons are unexercised; Audiobookshelf OIDC stays off, as planned. Found
  on the way: XCUITest waits for the app to idle, and the mark's endless animations kept it
  from ever idling — animations are dropped under `-uiTestReset`, as under Reduce Motion.

- [x] **B6: Downloads and offline.** Done 2026-10-15; eviction tests in the library, and a UI
  test that downloads the shortest book and relaunches the app with every request failing:
  the offline banner, the "On This iPhone" shelf, the book plays from the phone. A
  `DownloadManager` on a background `URLSession` (identifier
  `audio.own.bookplayer.downloads`): one task per file, resume data kept across kills, the
  app delegate hands iOS's completion back, an index of each book's record and files in
  Application Support (excluded from backup), Wi-Fi only, a storage cap enforced by
  `EvictionPolicy` (finished first, then longest unplayed, never the playing book). The
  detail's download button (arrow, ring, check), download badges on cards, Downloads under
  Settings, Offline Mode as a switch and as the no-network state, the offline Home, Library,
  Search and detail from the downloaded records, playback from local files with chapters read
  from them. Positions keep going to `PendingProgress` and are sent when the network is back;
  own.audio answers with the server's position, and a newer one from another device is told
  once ("moved to 4:12:08, where your iPad left off"). Not yet: bookmarks made offline (the
  screens hide them offline), Audiobookshelf's local sessions (an offline listen reaches the
  server as a position, not as listening time).

- [x] **B7: Live updates and other devices.** Done 2026-10-15; the resume rule has unit tests,
  a live test plays a second device on the demo server and sees its position by name, and a
  UI test does the same through the API and gets the question on screen. own.audio: `/events`
  in the foreground triggers a feed sync (since B4); the phone keeps the last position it saved
  for each book (`KnownPositions`), and when the server's position is another device's and
  more than 30 s away, Play asks "Continue from Car (6:40)?" against "Keep this iPhone's
  position" (`ResumeChoice`); a notice at launch was tried first and dropped — it sat over the
  screen and said the same thing as the question. Both kinds: positions re-read at foreground and every three
  minutes while a book plays, so Continue Listening and the cards follow the other devices
  (Audiobookshelf has no feed; its `/api/me` is cheap). Not done: socket.io for
  Audiobookshelf's deletions — the polling is enough for positions, and a removed book is
  noticed at the next list.

- [x] **B8: Import from the phone (own.audio).** Done 2026-10-16; the kit's upload calls have
  unit tests, the library's live test makes a book on the demo server from a generated
  one-second file (and the same import repeated answers the same book), the metadata reader is
  tested on the chaptered fixture, and the UI suite opens the import screen. The Files picker
  for audio files and folders; `ImportMetadata` fills title, author, cover and durations from
  the tags; files reordered by hand; a cover from the file or the photo library; who sees it;
  a warning over 100 MB on mobile data. `ImportManager`: each file copied into the app's folder
  (the picker's access ends with the screen), a signed link per file with the exact size, the
  bytes put to storage by a background `URLSession` that outlives the app, then `POST /books`
  with the import's id as the `Idempotency-Key`; an index keeps every import so a kill is
  resumed; failures shown on the Library with Try Again. Audiobookshelf's upload stays for
  later, as planned.

- [x] **B9: own.audio extras** (2026-10-16). Household: members and pictures, invites, join
  by code (the library on the phone starts again from a fresh snapshot), what is shared with
  the family (Share with the Family / Keep to Myself in the book's menu, owner only), storage
  and credit summary — copied from the music app's M10. Favourites were in B3. Quick switch
  between servers: a menu on Home, as the music app has. Still to do, in B9b: listening stats
  where a server has them (Audiobookshelf `/api/me/listening-stats`; own.audio when it reaches
  v2); narration (hosted servers that advertise the module in discovery) when its routes are
  in v2 shape — server work first; the app never sells credit.
- [x] **B9c: Narrate an ebook** (asked and done 2026-10-17). On hosted own.audio servers whose
  discovery lists the `narration` module: the Library's "+" offers *Narrate an Ebook…* beside the
  audio import; the sheet takes an EPUB/MOBI/text, title, the language it is written in and the
  one it is read in (only languages with a voice), a voice, one file or one per chapter, then
  asks the server for its character count and quote (`/api/v2/narration/estimate`, `/quote`),
  shows the family's credit, and starts the job (`/jobs`). `NarrationManager` keeps the job ids
  on disk and polls every 4 s in the foreground; the row in the Library shows the stage and the
  chapters done, failures say why, and the finished book comes through the catalogue sync.
  Audiobook translation stays a server matter (the hosted service translates podcast episodes
  only). Live test against a hosted server (`NARRATION_*` env; quotes, never starts a job).
- [x] **B9b: Downloads as the music app has them** (asked and done 2026-10-16). One button
  downloads a whole series, an author's books or a collection, with a ring and a count while
  they come; the Downloads screen grouped by server, with Retry Failed; Whole Library When
  Offline (the own.audio catalogue lists everything offline, books not on the phone greyed
  out, as the music app does with albums); Settings → Servers → ⓘ shows the account, the
  address, a connection check, and for own.audio the catalogue's size, when it was updated,
  and Update Now. Still open from B9: listening stats and narration.
- [ ] **B10: Platform.** CarPlay — done 2026-10-16: Continue Listening, Downloads, Library,
  Series, Authors; the system Now Playing with the speed on its rate button and the chapters
  behind Up Next; the car never asks where to continue, the newer position wins; Apple granted
  the CarPlay audio entitlement to this App ID on 2026-10-16 and `com.apple.developer.carplay-audio`
  is in the entitlements. Siri App Intents — done 2026-10-16: "Play *title* in own.book" and
  "Continue listening in own.book", `AudioPlaybackIntent`s matched against the library (the
  downloads offline), phrases in English and Czech (`AppShortcuts.xcstrings`). iPad — done
  2026-10-16: the Library tab is a `NavigationSplitView` with the sections in a sidebar
  (`IPadTests` on the iPad Air simulator). Continue Listening widget — done 2026-10-16: the
  `OwnAudioBooksWidgets` extension reads a snapshot the app writes into the App Group
  `group.audio.own.bookplayer` (`Shared/WidgetSnapshot.swift`), small and medium, a tap opens
  `ownbook://play/<id>`. Live Activity — built 2026-10-16, removed 2026-10-24: it was a
  second player on the lock screen under the system's Now Playing controls, and its updates
  every 15 s cost battery; the lock screen, Dynamic Island and CarPlay keep the system's Now
  Playing. CarPlay and the widget are each to be seen on a device before B10 is ticked.
- [ ] **B11: Polish, accessibility, tests.** In progress 2026-10-16: every icon button carries
  a label and the scrubber reads "12:04 of 49:23" (audited); Reduce Motion and 44 pt targets
  are in `Theme`; `MisuseTests` (wrong sign-ins, hammered player, stop while loading, restless
  navigation and odd searches, interruptions, killed mid-download — `SERVER_DOWNLOAD_BOOK`),
  `LargeTextTests` (every main screen at AccessibilityXXXL, screenshots for a look),
  `testLaunchPerformance` (cold start, five launches). Streaming hardened 2026-10-17 after the
  music app's report: three minutes fetched ahead, `isBuffering` instead of gaps, a listening
  cache (`TrackFileCache` in Caches, 1 GB LRU, Wi-Fi only, HLS left out) that the engine's
  `partLocator` consults before each part. App size: 5.6 MB installed, the widget
  extension 200 KB. Still to do: the Czech re-read on every screen, both colour schemes by eye,
  a 500-book library, the sleep-timer / speed / two-factor / mobile-data UI tests.
- [ ] **B12: Release.** Icon (its own, not a recolour of the music icon), App Store texts in
  English and Czech, screenshots from the UI test pipeline on a demo server, `PRIVACY.md`,
  `PrivacyInfo.xcprivacy`, TestFlight under `audio.own.bookplayer`, then the App Store;
  listings on Audiobookshelf's third-party apps page and own.audio's site. v2 leaves draft
  when this app ships on it.

### Narration as the web console has it (planned 2026-11-22)

The hosted service's paid creation features, in the same steps and the same words as the web
console and the Mac app. The shared spec for every own.audio client is kept with the hosted
service; what this app needs from it is here. **Wording**: the web console's catalog
(`own-audio-foss/i18n/strings/generate.json`, public) — copy en + cs from it into
`scripts/make-catalog.py`, never rephrase; a missing sentence goes into that catalog first.
Order: B13 → B15 → B14 → B16 → B17. Each phase: package tests, `NarrationTests` + Czech UI
tests, the live quote test, CHANGELOG, the guide's "Narrating an ebook" section, one commit.

- [ ] **B13: Voice models** (M). On a server whose `GET /api/v2/narration/voice-tiers` answers
  two or more tiers, the sheet's voice step gets the cards the web shows: name, a **Preview**
  badge for a Preview model (with "Google may change it or withdraw it" as its hint), "About
  $X per hour of audio" for the language it is read in, greyed "Not available in this
  language", and **Listen** when the tier sends a `sample_url` for that language (one sample
  at a time; the book pauses and is not resumed by itself; the sample never enters Now
  Playing, history or CarPlay). The default tier is preselected; the voice list is
  `voices?tier=`; changing the tier clears the voice. `voice_tier` goes into the quote and the
  job only when the picker is shown — with 0–1 tiers or a 404/501 the sheet is as today.
  *Files:* `OwnAudioKit/Narration.swift` (`VoiceTier`, `voiceTiers()`, `voices(tier:)`, the
  quote's new fields), `BookLibrary/BookNarration.swift` (`NarrationOptions.tiers`),
  `Library/NarrateBookView.swift`. *Tests:* decoding with and without `sample_url` and with an
  unknown tier id; the no-picker path; tier change clears the voice; live quote per tier.
- [ ] **B14: Covers** (M). The cover choice after title and author: Make one for me · Describe
  it (the default brief from `GET /narration/cover-prompt`, editable, Reset) · The book's own
  cover (when the server accepts `cover_mode=book`) · No cover; "Print the title on the cover";
  "The cover is free." Later, when the server routes it: **Make a New Cover** on a narrated
  book's detail, owner only, while free regenerations are left. *Files:* `NarrateBookView.swift`,
  `BookDetailView.swift`, `Narration.swift`. *Tests:* each mode's multipart fields; `custom`
  without a brief is not sendable.
- [ ] **B15: The quote and the refusals** (S). The confirm step in the web's order: Estimated
  characters, Translation (only when translating), Narration, Voice model, Cover — Free, Total
  price, then "The price shown is the most you pay. You pay only for what is actually made."
  and the family's credit as information. Any change re-quotes; no start without a fresh quote;
  the button is disabled from tap to answer and the job is never retried by itself. Refusals
  by problem `code`: `insufficient_credit` → "There isn't enough credit in the family for
  this." (no pointer to where credit is bought — the rule this app already keeps),
  `daily_cap_reached` with the limit from the answer (never a number in the app),
  `too_many_jobs`, `email_unverified`, a withdrawn voice model (re-read the tiers, fall back to
  the default, clear the voice). A failed job says what was charged (`charged_price_cents`:
  "You have not been charged." or "You were charged {amount} for the part already made…").
  *Files:* `NarrateBookView.swift`, `NarrationManager.swift`, `OwnAudioSource.sourceError`.
  *Tests:* each code mapped; failure sentence from the charge.
- [ ] **B16: Translate an ebook** (M). A second item in the Library's "+": **Translate an
  Ebook…**, the same sheet with both languages shown and required to differ, the line "The
  translated audiobook is made for your household's own listening and stays in your library."
  on the confirm step, and Start Translating. Shown when the server's modules say
  `book_translation`, or — until it sends that flag — `narration` and `translation` together.
  When the server's books carry a `language`: the detail shows it, and "Translated from
  {language}" with the original's translations. Later, when the server has it: **Translate…**
  on a book narrated here, without uploading it again. *Tests:* the gate; target ≠ source; the
  notice on the confirm step.
- [ ] **B17: Store texts and the guide** (S). `AppStore/README.md`'s "The only paid thing … is
  the optional hosted storage" is no longer true (narration spends credit); reword it and keep
  narration out of the description as today. `review_notes.txt` unchanged: the review account
  is on a server without the module. Guide: the voice model, the cover and the price lines.
  **Review risk:** ordering a paid service with credit bought outside the app; nothing here is
  sold or linked in the app, and the confirm step names no place to buy credit.

Later: Audiobookshelf upload and podcast libraries (the podcast app), ebooks (never — not an
audio app), ratings (Audiobookshelf has none; own.audio does not rate books), Plex, Universal
Links for family invites, Shortcuts in Czech.

## What this app needs from the own.audio server

Tracked in the server's `docs/api-v2-plan.md`; the app hides what is missing until then.

1. Series and collections as resources, or at least `GET /books?series_id=` and a series
   list — until then series are built from the catalogue on the phone, which is fine for a
   household library.
2. Books, authors, narrators and series in `GET /search`.
3. `PATCH` and `DELETE /books/{id}`, file reorder and delete, cover replace (owner only).
4. Bookmarks in `/sync/push`, so a bookmark made in the car offline is not special.
5. `include=files,chapters` on list pages, or the app relies on the snapshot — it does.
6. Chapter extraction from M4B/ID3 at upload; until then decision 3.
7. The narration routes in v2 shape and in the open document, with a `modules` flag. For
   B13–B16 also: `sample_url` per tier and language, a code (not only English text) on a
   failed job, a list of the caller's running jobs, `modules.book_translation`, `Book.language`.
8. Allow-list entries for this app's bundle id and Google client id on every server that should
   offer Apple and Google sign-in.

## Test servers

Credentials live in the gitignored `test-servers.local.env`; the variables are listed at the
top of `scripts/test-servers.sh`. An Audiobookshelf 2.37 with a few dozen books, series and
narrators, and own.audio's demo servers. A throwaway Audiobookshelf:
`docker run -d -p 13378:80 -v <books>:/audiobooks -v <config>:/config -v <metadata>:/metadata
ghcr.io/advplyr/audiobookshelf`, then create the admin and a book library in its web UI.
