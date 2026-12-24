# Kilele

A free, native macOS notch app written from scratch (2026-10-26) after Notchy went paid. "Kilele" is a working name (Swahili for "peak"). No code, assets or name from Notchy; nothing reverse-engineered.

## Build and run

- `./scripts/build.sh` builds `build/Kilele.app` (ad-hoc signed). `./scripts/build.sh --install` also copies it to `/Applications` and opens it.
- Built with the command-line tools only (Swift 6.4, macOS 27 SDK), no Xcode. In this SDK SwiftUI's `@State` is a macro whose plugin ships only with Xcode, so **don't use `@State`** (or other SwiftUI macros): keep view state in the `ObservableObject` models (`NotchModel.dropping`, `NotchModel.openAtLogin`, `Shelf.hovered`).
- Language mode Swift 5 (tools 5.9). Models aren't `@MainActor`; they're updated on the main queue via GCD.
- Rebuilding changes the ad-hoc signature, so macOS may ask again for Calendar, Reminders and Automation access.
- Quit Notchy before running Kilele, otherwise the two overlap in the notch.

## How it works

- `NotchController.swift`: a borderless, non-activating `NSPanel` above the menu bar (`.mainMenu + 3`, on all Spaces and over full-screen apps), the size of the expanded notch and centred at the top of the notched screen (or the main screen). The notch size comes from `safeAreaInsets.top` and `auxiliaryTopLeftArea`/`auxiliaryTopRightArea`. While collapsed the panel ignores the mouse, so clicks pass through. Global and local monitors for mouse moved, dragged and up decide when to expand (0.12 s hover, or 0.05 s when dragging files) and collapse (0.35 s after leaving; never while a mouse button is held or a menu is open).
- `NotchView.swift`: the black shape (rounded bottom corners) sized collapsed, collapsed with wings (music artwork and equaliser, or a notice), or expanded with the **Now** tab (now playing plus agenda) and **Shelf** tab, and a settings menu (Open at login via `SMAppService`, show music beside the notch, Quit).
- `NowPlaying.swift`: follows Music and Spotify through their public distributed notifications (`com.apple.Music.playerInfo`, `com.spotify.client.PlaybackStateChanged`), so no permission is needed to see what's playing. Artwork and play/pause/next/previous use AppleScript (Automation permission, asked once per app). At launch it asks only players that are already running, so none get launched. Browser audio isn't covered yet; the open-source mediaremote-adapter (github.com/ungive/mediaremote-adapter, BSD-3) would add it.
- `Shelf.swift`: dropped files are kept as bookmarks in UserDefaults; drag tiles back out, double-click to open, right-click for Show in Finder or Remove.
- `Agenda.swift`: EventKit full access (asked the first time the notch opens), the next 4 events today or tomorrow (including one under way), and up to 4 reminders due by the end of today, which can be ticked off.
- `HUD.swift`: volume and mute (CoreAudio virtual main volume, following the default output device), power (IOKit power-source notifications: plug/unplug, dropping to 20% or 10%), and Bluetooth connect/disconnect (IOBluetooth; devices already connected in the first 3 s are ignored). macOS still shows its own volume pop-up; brightness isn't shown (it needs a private API).

## Wider notch (2026-10-26)

- Expanded size is `max(720, notch + 540)` wide (760 on the user's 1800-wide screen) by notch + 170 tall, at the user's request ("wider, like Notchy"). The now-playing card is 300 wide.

## Tsuzuri link (2026-10-26)

- `Notes.swift` connects Kilele to the user's Tsuzuri workspace, `~/Documents/notes` (override with `KILELE_NOTES` for testing). The **Notes** tab appears only if `Inbox.md` exists there. Reading or writing it makes macOS ask once for access to Documents.
- **Capture:** the field plus Enter adds `- text` to Inbox.md, filling the empty `- ` bullet Inbox keeps, otherwise going after the last item.
- **Due today:** unticked `- [ ]` to-dos with an `@YYYY-MM-DD` of today or earlier (overdue shown in orange), from every note except Templates, skipping fenced code; this matches Tsuzuri's `core.todoRe` and due dates. Ticking re-reads the note and finds the same unticked text, even if the line moved (e.g. after a phone sync), before writing `[x]`; if it's gone, nothing is written.
- **In progress:** cards under `## In progress` in the ```board block of Tasks.md, each opening its first `[[link]]` (or Tasks).
- **Shelf into notes:** hover button or right-click "Add to notes" copies the file into `notes/assets/` (`name-2.ext` on a clash) and adds a link to Inbox in Tsuzuri's own format (`![stem](…)` for images, `[▶ stem](…)` video, `[♪ stem](…)` audio, `[📎 file](…)` otherwise; target in `<…>` when it has spaces or parentheses). Files over 25 MB are refused, since notes sync to the phone through GitHub.
- **Open in Tsuzuri:** Today, Home and Inbox buttons, and each to-do's note name, open a new iTerm window (Terminal if iTerm is missing) and type `tsuzuri …` into the user's shell, so `~/bin` and `TSUZURI_WORKSPACE` from .zshrc apply. Needs Automation permission for iTerm.
- **Sync:** after any write, `~/bin/notes-sync <root>` runs 15 s after the last change, with Homebrew and ~/bin on PATH.
- Collapsing the notch calls `panel.resignKey()`, so the capture field never keeps the keyboard once the notch folds away.
- Tested with a compiled harness against a copy of the notes (no .git, no Private): due-today selection, In progress cards, ticking, Inbox capture, and attaching with name clashes all matched Tsuzuri's formats.

## Pill mode (2026-10-26)

- On by default (`NotchModel.pillMode`, gear menu "Pill mode (icons beside the notch)"). Collapsed, the black extends 84 pt either side of the notch with quick-access icons: left Shelf (badge = items) and quick note (opens Notes with the cursor in the Inbox box; only once the notes folder is reachable); right music (play/pause when a player is loaded, bouncing bars while it plays, otherwise opens Now) and the next timed event today as `HH:mm` (otherwise a calendar icon; opens Now). Notices (volume, battery, Bluetooth) take over the wings for 1.8 s as before. With pill mode off, music wings work as before ("Show music beside the notch").
- Hover: in pill mode only the notch itself (±4 pt) opens the panel; over the wings the panel takes clicks (`ignoresMouseEvents` toggled by pointer position) without expanding. Dragging files over any part opens the Shelf. A 10 Hz timer also calls `track`, because mouse-moved events don't reliably reach a non-key panel; a held mouse button counts as dragging, so dragging windows past the notch doesn't open it.
- `FirstClickHostingView` accepts the first mouse click, so pill icons work on a single click on the never-active panel.
- `Agenda.startIfAllowed()` loads events at launch only if Calendar access was already granted (no prompt at launch), and reloads every 5 minutes, so the pill's next-event time stays current.

## Lessons (2026-10-26)

- **Never call something that can wait on a privacy prompt on the main thread.** `IOBluetoothDevice.register(forConnectNotifications:)` blocks on a semaphore until the Bluetooth prompt is answered, which left the notch blank (no window). It now runs on its own thread with a run loop, and callbacks hop to main. Likewise the first check of `~/Documents/notes` runs on the notes queue (`Notes.available` is published), and `reload()` re-checks it each time the notch opens, so allowing Documents access later just works.
- From the terminal, prompts are attributed to the terminal, which already has access, so such hangs only show when launched normally (`open` / Finder / login). Test with `./scripts/build.sh --install`, and use `sample Kilele 1` to see where the main thread is stuck.
- `withExtendedLifetime(delegate) { app.run() }`: NSApplication holds its delegate weakly.
- Every ad-hoc build is a new signature, so macOS asks again for Bluetooth, Calendar, Reminders, Documents and Automation. `scripts/make-signing-identity.sh` (run once by the user: Claude is blocked from changing the keychain) creates a self-signed "Kilele Local Signing" code-signing identity in the login keychain (not trusted; codesign allowed via `-T`). `build.sh` signs with it when present, otherwise ad-hoc, so permissions are asked once more after switching and then remembered.

## Browser and system-wide now playing (2026-10-26)

- Uses **mediaremote-adapter** v0.7.7 (github.com/ungive/mediaremote-adapter, BSD-3-Clause, commit e3ff502), downloaded with the user's OK and vendored in `Vendor/mediaremote-adapter` (no .git). Source reviewed: no network access or file writes; it launches a process only in its `test` command (its own test client). It's the same helper Notchy bundled, used as its README documents.
- `scripts/build-adapter.sh` builds it with cmake (Homebrew) and runs its `test`. `scripts/build.sh` then bundles `MediaRemoteAdapter.framework`, `mediaremote-adapter.pl` and its `LICENSE` (required by BSD-3) into `Contents/Resources/MediaRemoteAdapter/`, signing the framework ad-hoc before the app. Without the build, Kilele is Music/Spotify only.
- `MediaRemoteAdapter.swift`: runs `/usr/bin/perl mediaremote-adapter.pl <framework> stream --debounce=150` (only Apple's own binaries may read system Now Playing since macOS 15.4, hence perl). It parses one JSON line per change (`{type, diff, payload}`; diffs merge into the last full payload, `null` removes a key), decodes `artworkData` (base64) only when it changes, and names the source from `parentApplicationBundleIdentifier` (the browser for web players) or `bundleIdentifier`. Controls: `send 2` play/pause, `send 4` next, `send 5` previous. If the stream dies after working, it restarts (2 s, up to 5 times); if it never produced output, `NowPlaying` falls back to the Music/Spotify notifications plus AppleScript. The perl process is terminated on quit.
- `NowPlaying` now exposes `hasMedia` and `source` (app name), which the views use instead of `player`.
- Status: the user ran `scripts/build-adapter.sh` (self-test passed on macOS 27) and `build.sh --install` on 2026-10-26. Verified: the bundled perl `stream` runs under Kilele, and the pill's music icon picked up paused media (▶) that the Music/Spotify-only version couldn't see. Claude can't run the adapter build itself without a permission rule (downloaded code).

## Repository

- GitHub: `Kimina-Santuri/kilele` (private), branch `main`. The vendored adapter keeps its LICENSE; its build output is gitignored.

## 0.2.0 feature batch (2026-10-26)

Tabs are now **Now** (music), **Today** (calendar, countdown, studio), **Notes** and **Shelf**; the top strip also has a camera-mirror button and the gear. The expanded notch is notch + 190 tall; pill wings are 104 pt.

- **Music** (`Audio.swift`, `Lyrics.swift`, `MediaRemoteAdapter.swift`): the adapter stream uses `--micros`, giving duration, elapsed time, timestamp and rate; `NowPlaying.position(at:)` extrapolates the position, and the scrubber (`Scrubber`) seeks via the adapter's `seek <micros>` when released. Output switcher: CoreAudio outputs, setting the default and system output. Synced lyrics from LRCLIB (`/api/get`, then `/api/search`; for web titles "Artist - Song (Official Video)" a cleaned second guess), shown as the current and next line; only title, artist and length are sent; toggle in the gear menu. Tap tempo (last 8 taps, resets after 2 s). Mic: `kAudioDevicePropertyDeviceIsRunningSomewhere` on the default input (no permission); the pill shows an orange mic while it's in use, and clicking mutes (the mute switch if settable, else input volume 0 and back).
- **Time** (`Agenda.swift`, `StudioSlots.swift`): `upcoming` holds timed events to the end of tomorrow. `session(at:)` is the event in progress, `countdownTarget(at:)` the pinned event (📌 in Today, stored as eventIdentifier) or the next one. The pill clock shows focus time, else "Xm left" in the current event, else the countdown (within 7 days). A nudge (Tink + notice) comes 10 minutes before the current event ends. Studio: POST to the bookings site's public `next_open_times()` with its publishable key (public by design), at most once a minute when the notch opens; rows open `book.html?space=<slug>`.
- **Notes** (`Focus.swift`, `Notes.swift`): capture target Inbox or Today (today's journal, created with `tsuzuri today -n` under `TSUZURI_WORKSPACE=root`, or a plain note if Tsuzuri is missing), filling the `## Log` section's empty bullet or going after its last item. Focus 25/50/90 min (the capture text becomes the label); a finished session, or one stopped after 5+ min, is logged as `- HH:mm–HH:mm · N min focus: label` in Log. Voice memos: AVAudioRecorder AAC mono 64 kbps to a temp file, then `attach(moving:)` into `assets/` with a ♪ link (Inbox or journal).
- **Everyday** (`Everyday.swift`, `Updater.swift`): AutoShelf watches ~/Downloads and the screenshot folder (`com.apple.screencapture` location, default Desktop) with DispatchSource on its own queue (Downloads/Desktop permission prompts can't block drawing). Partial downloads (.crdownload/.download/.part) show a downloading icon; new finished files and "Screenshot…"/"Screen Recording…" files go to the shelf once their size settles. AirDrop via `NSSharingService(.sendViaAirDrop)` (hover button or right-click). Hot keys via Carbon `RegisterEventHotKey` (no permission): ⌃⌥Space opens/closes, ⌃⌥N opens quick capture; opened by key, the notch stays until the pointer has been in and out, Esc, or the shortcut again. Camera mirror: AVCaptureSession shown in the open notch, stopped when it closes. Updater: daily, and 30 s after launch, checks the latest release of Kimina-Santuri/kilele (public API, else `gh` with the user's login), downloads `Kilele.zip`, and installs only if `codesign --verify` passes and the designated requirement equals the running copy's; then trashes the old app, copies the new one and relaunches. `scripts/release.sh VERSION [notes]` sets the version, builds, zips, commits, tags, pushes and creates the release (the user runs it).
- New Info.plist usage strings: microphone, camera, Downloads, Desktop. Version 0.2.0 (build 2).
- Tested with a compiled harness: LRC parsing; real LRCLIB lookups (exact and YouTube-style titles); live studio slots; journal capture and focus logging into a copy of the notes (Log section, via `tsuzuri today -n`); tap tempo; span formatting; version comparison. Installed and checked: window drawn, main thread idle, pill showing playback bars and the countdown.

## Calendar pills and chooser (2026-10-26)

- The user asked for events as pills, and thought Kilele read Apple Calendar rather than Google. Checked: the Mac's Calendar app already has the Google calendars (kimina@santuri.org, djpractice@santuri.org, Santuri Studio, Workstations, ZAHABU Events, SEMA Classroom Studio) and Kilele was reading them; what the user wanted was to hide clutter and choose calendars.
- `Agenda`: `calendars` (all event calendars, sorted by account/source title then name), `hidden` (calendar identifiers in UserDefaults `hiddenCalendars`; on first run Birthdays, Siri Suggestions and Scheduled Reminders are hidden), `toggle(_:)`, `isShown(_:)`. Events now come from the shown calendars only, looking 7 days ahead (all-day events only if they start today). The list shows up to 6; `upcoming` (timed) feeds the countdown, session timer and pill.
- Today tab, left: "COMING UP" with a **Calendars** menu (sections per account, checkmarks), a **DayTimeline** (the last hour plus the next 11 as a track, events as calendar-coloured bars, an orange now marker, hour labels every 3 h), and **EventPill**s (capsule in calendar colour; NOW/time/TMRW/weekday label; pin to count down; brighter while it's on). Reminders are grey pills with a tick-off circle.
- Developer aid: launching with `--open <now|today|notes|shelf>` opens the notch on that tab after 1.5 s and holds it open (`open -a /Applications/Kilele.app --args --open today`), so screenshots can be taken without hovering. Checked this way with the user's real calendars.


## Notifications from other apps (2026-10-26)

- The user asked to see system notifications (iMessage, email, …) in Kilele and stop macOS's own banners so they aren't doubled.
- `Alerts.swift` reads macOS's notification record, `~/Library/Group Containers/group.com.apple.usernoted/db2/db` (SQLite, WAL), read-only via `libsqlite3`: `record` joined to `app`; `record.data` is a binary plist with `app` (bundle id, proper case), `date` (reference-date seconds) and `req` {`titl`, `subt`, `body`, `durl` (Messages: `messages://open…`)}. Checked on macOS 27 (db version 19). Polls every 2 s on its own queue and reads only when `db`/`db-wal` change; the first read is history (no pop-ups); later unseen uuids from the last 2 minutes call `onNew` (newest of a burst). Items: last 24 h, minus muted apps (`mutedAlertApps`) and dismissed uuids (`dismissedAlerts`); Kilele never writes the database. Notifications cleared in Notification Center, or read on the phone for Messages, disappear here too.
- **Access:** needs Full Disk Access (macOS refuses silently, no prompt); the Alerts tab says so with a button to Privacy & Security › Full Disk Access. The user grants it (Claude may not change security settings).
- **Banners:** no API lets Kilele suppress other apps' banners. The Apps menu has, per app, a link to System Settings › Notifications › that app (`x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=…`), where Alert style "None" with "Show in Notification Centre" left on keeps them recorded but silent on screen.
- **UI:** an **Alerts** tab (after Today; title shows the unread count; opening it marks all read) with two columns of cards (icon, title, subtitle · body, age; click opens the link or app; right-click Dismiss / Hide app), an **Apps** menu and **Clear**. New ones drop down from the collapsed notch as a peek (460 wide, notch + 64 tall) for 6 s, held while the pointer is on it; click opens, × hides; hovering the notch with a peek opens the Alerts tab. Pill: a bell with the unread count appears on the left while there are unread notifications (wings now 112). Gear menu: "Show new notifications from the notch".
- Tested with a harness compiled against the real database (run from the terminal, which has access): 12 items from Messages, WhatsApp, Claude, CleanMyMac and Script Editor parsed; an `osascript display notification` posted during the run triggered `onNew` within a few seconds. The installed app showed the access message, as expected before Full Disk Access.
- **Replacing banners (follow-up, same day):** the user pointed out Notchy stopped the system banners. On macOS 27 a banner is, in `com.apple.notificationcenterui`'s Accessibility tree, an AXGroup with subrole `AXNotificationCenterBanner`, AXIdentifier = the notification's uuid (same as `record.uuid`), description "App, title, body", child texts with identifiers `title`/`body`, and a custom action `Name:Close`. Performing Close 1.5 s after the banner appeared left the record in place, but closing within 0.3 s (as the catcher does) clears the notification: it never reaches Notification Center or the database. So `Alerts` keeps its own copy of every banner it closes (`kept`, UserDefaults `keptAlerts`, 24 h; no link, so clicking opens the app) and merges it into the list. `BannerCatcher` (in `Alerts.swift`) scans every 0.3 s on its own queue (skips everything without Accessibility trust); for a banner not yet handled it asks `Alerts.caught` on main, which accepts only if `replaceBanners` is on, the database has been read (`known` set) and the uuid isn't in it yet (so Notification Center's own list is never closed), and the app isn't muted; then it shows the peek at once and closes the banner. The database copy that arrives seconds later is skipped (`peeked`), and opening a peek looks up the record's link by id. App bundle id comes from running apps by name, else from known apps. Toggle "Replace macOS banners with the notch" in the Apps menu (default on); the Alerts tab shows an Allow button when Accessibility isn't granted (it calls `AXIsProcessTrustedWithOptions` with prompt; the user switches it on). Tested with a harness run from the terminal (trusted): the test notification was shown and its banner closed within 0.3 s (screenshot showed no banner).

## Do not disturb (2026-10-26)

- A moon button beside the camera button (`QuietButton`). It toggles `Alerts.quiet` (UserDefaults `quiet`): no peeks, and (with Accessibility) every new banner is closed silently and kept in the Alerts tab, muted apps included. macOS still plays notification sounds; only a real Focus stops those.
- If the user creates Shortcuts named exactly "Kilele DND On" and "Kilele DND Off" (each a "Set Focus" action), the toggle runs them with `/usr/bin/shortcuts run`, so macOS's Do Not Disturb (sounds, iPhone) follows. There's no public API to set Focus directly.
- `systemFocus`: the active Focus's name from `~/Library/DoNotDisturb/DB/Assertions.json` (`storeAssertionRecords[0].assertionDetails.assertionDetailsModeIdentifier`, named via ModeConfigurations.json), read every 2 s with the notification poll (needs Full Disk Access). The moon is lit, and peeks are held, while either is on. The Assertions format with an active Focus wasn't observed (none was on); it's parsed defensively.
- Tested with the harness (`quiet` set in its defaults): the test banner was closed with no peek.
- **Tab strip (2026-10-26):** with five tabs the left side overflowed and "Shelf" slid under the physical notch. The strip is now two fixed-width halves, each `(expanded width − notch) / 2 − 32`: Now, Today, Alerts on the left; Notes, Shelf, then mirror, moon and gear on the right. Checked by screenshot.

## Daily proverb and ASCII animation (2026-10-26)

- `Daily.swift`: 32 short quotes from science-fiction writers and scientists (Clarke, Asimov, Le Guin, Butler, Gibson, Herbert, Adams, Dick, Vonnegut, Heinlein, Liu Cixin, Sagan, Feynman, Einstein, Curie, Bohr, Hawking, Newton, Rubin, Meitner, Tyson, Jemison; replaced the first version's Swahili proverbs at the user's request). Only well-sourced wording; known misattributions (e.g. Feynman's "questions that can't be answered", Asimov's "That's funny", Sagan's "Somewhere, something incredible") are deliberately left out. Bundled, no network. Plus 10 procedural ASCII animations (rain, waves, stars, vinyl, levels, sunrise, bounce, fire, dancer, code), each a function of time giving 5 lines of 24 characters. Both are picked from the day count since 1970 (animation index `(day * 7 + 3) % 10`, so pairs vary), so they change at midnight; the random-looking parts are a hash seeded by the day too. `DailyAnimation` runs at 8 fps in a monospaced 10 pt font.
- The quote (`DailyCard`) shows in the Now tab's right pane whenever there are no lyrics to follow: nothing playing, no synced lyrics, or lyrics turned off.
- The animation (`DailyBackdrop`) fills the whole open notch behind every tab at 4.5% white (first 7%, then made fainter at the user's request), at the user's request: animations take (time, columns, rows) and draw on a `Grid` sized from the space (11 pt monospaced; cell width from "M", height from `NSLayoutManager.defaultLineHeight`), so they scale (the vinyl and sun are drawn as circles, dancers tile across, fire has several flames). Hit testing is off, so it never takes clicks.
- Checked by rendering frames as text (every frame 24×5) and a screenshot cropped to the notch. **Screenshot only the notch area** (e.g. `screencapture -R` inside the panel): full-screen captures pick up whatever the user has open.

## See-through notch (2026-10-26)

- `NotchModel.seeThrough` (UserDefaults `seeThrough`, default on; gear menu "See-through when open"). Open, or while a notification peek shows, `NotchBackground` is an `NSVisualEffectView` (`.hudWindow`, behind-window, always active, dark appearance) under 30% black, with a darker band the height of the notch (the tab strip: a further 45% black, still see-through, at the user's request) fading into the glass over 16 pt. The collapsed pill (and wings) uses the same glass without the black band, at the user's request; the physical notch hides the middle. The gear toggle is "See-through (frosted glass)" and covers both.
- **Verified in the installed app (2026-10-26):** after the user turned on Accessibility, a test `display notification` dropped down from the notch as a frosted peek (icon, title, body, ×) and no macOS banner was left open (0 `AXNotificationCenterBanner` elements under 1.5 s later).

## 0.3.0 release (2026-10-26)

- Released with `scripts/release.sh 0.3.0` (run by Claude at the user's request). The installed copy (built as 0.2.0) updated itself through gear › Check for updates › Update: download, signature check, swap and relaunch all worked, the first real run of the updater's install path.

## 2026-11-08: Public repo, MIT

- User's request: list Kilele on kimina.co.ke's Tech page and make this repo public. Added `LICENSE` (MIT, same as push2-traktor and alien-orrery) and a Licence line in the README; the bundled mediaremote-adapter keeps its BSD-3 licence.
- Checked before going public: no secrets in the files or history. The only key is the Santuri Bookings publishable key in `StudioSlots.swift`, which is public by design. The user accepted that these notes name djpractice@santuri.org and the Santuri calendar names.
- `Updater.swift` now uses GitHub's public API (no `gh` needed) because the repo is public.

## 2026-11-11: CPU use cut from ~15% to ~2%
- User's question: why Kilele uses 16% of a core. Profiled with `sample` (10 s) on the running app (up 2 days, audio playing in Brave).
- **Equaliser bars (~8-10%):** `EqualizerBars` was a SwiftUI `TimelineView` at 24 fps, and every frame made `NSHostingView` re-lay-out the whole notch window. Now an `NSViewRepresentable` with four `CALayer`s and a repeating `bounds.size.height` animation (same motion: 3 pt to full height, ~1 s cycle, bars out of step), run by the window server. Test window with a 20-view tree: old 4% of a core, new 0.3%; captures show the bars moving and looking the same.
- **Banner catcher (~4%):** `BannerCatcher` listed every running app and walked Notification Center's AX tree every 0.3 s. Now `tick()` keeps the `NSRunningApplication` (refound only if it quits) and each 0.3 s reads only the window count; a change (a banner arrives as a new window: 4 → 5 when a test notification showed) means full scans for 8 s, otherwise a full scan every 3 s as a fallback. Still about 1.7% for the cheap check; an `AXObserver` on window creation could remove it.
- After installing: 1.8% over 60 s (Kilele showed nothing playing then, so the bars weren't on screen; their cost was checked in the test window instead). Not verified: a real banner being closed by the new scanner (the window-count change was checked with a probe, not the app), the bars in the real notch with music playing.

## 2026-11-29: Ngome integration

- The user's request: Kilele integrations with Ngome (their HQ app, `~/Documents/ngome`, the notes hub since
  2026-11-28). All four options picked. `NgomeLink` (`Ngome.swift`) reads Ngome's
  `~/Library/Application Support/Ngome/status.json` when the notch opens (only if the file changed) and sends
  `ngome://` links; Kilele never writes Ngome's data. `NgomeLink.isInstalled` = some app handles `ngome://`.
- **Notes open in Ngome:** `Notes.open(_:)` (Today/Home/Inbox pills, to-do note names, In-progress cards) opens
  `ngome://today` or `ngome://note?name=…`; falls back to `openTsuzuri` (iTerm) when Ngome isn't installed. Capture to
  Today still creates the journal with `tsuzuri today -n` (Ngome's own is byte-identical).
- **Studio card** (Today tab, right column, under the countdown): newest project (cover from Ngome's art or a letter,
  title → project page in Ngome, BPM · key · status · age, play its demo inside Kilele with AVAudioPlayer, Open in
  Live), next gig ("🎤 venue in N d"), ⚑ attention count (→ Ngome Overview) and ⌘K (→ palette). Studio slots drop to 2
  rows while the card shows.
- **Shelf:** audio tiles get a hover waveform menu and right-click "Set as demo for ▸" (Ngome's 8 recent projects →
  `ngome://demo`); any file gets "Add to project note ▸" for projects with a note (`Notes.attach(_:into:)` copies into
  `notes/assets/` and appends the link at the end of that note; refuses notes outside the notes folder).
- **⌃⌥K** (Carbon hot key) opens Ngome's command palette from any app; a notice if Ngome isn't installed.
- Checked 2026-11-29 (installed in /Applications, `--open today`, screenshot of Kilele's panel only): the studio card
  showed Kata Kata (128 BPM · 1 day ago, Open in Live, ⚑ 8, ⌘K). ⌃⌥K brought Ngome up with the palette. Not tried:
  the shelf menus, Kilele's note buttons by click (the same links were checked with `open`), demo playback (no project
  has a demo yet), cover art (none set). The 2026-11-11 CPU changes were still uncommitted and are in this build too.
- 2026-11-29: committed and pushed at the user's request (05fa683). Not released: 0.3.0 is still the latest release.

## 2026-11-30: follows Ngome's notes folder

- `Notes.root` is now looked up on each use: `KILELE_NOTES`, else `notesRoot` from Ngome's status.json when that
  folder exists, else ~/Documents/notes. A change in Ngome's Settings applies without restarting Kilele.
- notes-sync runs only when the folder is a git repo (same rule as Ngome). Capture creates `Inbox.md` (`# Inbox`)
  when the notebook has none (an Obsidian vault). "Notes available" = the folder exists.
- Verified: build; root resolution on four cases (no status file, missing folder, other folder, the real setting
  = ~/Documents/notes). Installed. Not tried: an actual capture into a non-default notebook (the user's setting is
  still ~/Documents/notes).

## 2026-11-30: Ngome notifications, DND look

- Ngome notifications open the right item: `NgomeLink.notificationLink` matches title/body against status.json `notifications` (user confirmed click-through works).
- BannerCatcher never closes a banner with Allow actions / "Notifications may include" (it had closed the macOS permission prompt, leaving Ngome denied).
- DND indicator: off = dim outline moon; on = purple pill with filled moon and "Quiet" (or the Focus name). The user had read purple as off.

## 2026-12-05: lighter on the CPU

Measured with `sample` (10 s): the banner watcher (`BannerCatcher`) was the main cost, about 62 busy samples per 10 s,
and asking Notification Center for its windows every 0.3 s cost NotificationCenter about as much again (both ~70 CPU
minutes over 4 days of uptime).
- `BannerCatcher` now registers an AXObserver on Notification Center (window created/destroyed) and looks at once when
  told. The fallback tick is 1 s (leeway 250 ms): the window count every 3 s, a full look every ~10 s, every tick for
  8 s after a change (3 s and 1 s cadences if the observer can't be set up). `AXIsProcessTrusted` re-asked every 30
  ticks. Does nothing while banners aren't replaced and Quiet is off (`enabled`). `bannerWatch` in Kilele's defaults
  records whether the observer registered.
- Pointer: the 10 Hz poll runs `track` only when the pointer/button changed (or once a second); mouse moves far from
  the closed notch (260 pt below the top or 500 pt to either side) take one full pass, then return early.
- Alerts: Focus JSON parsed only when its files' dates change; timer tolerances.
- Verified: observer registers (`windowCreated=true destroyed=true`) and fires (6 events for one banner); three test
  banners from `osascript display notification` caught and kept; banner watcher ~8 busy samples per 10 s after start-up
  (was 62). Installed in /Applications. Released as 0.4.1 (2026-12-05). Not checked: Quiet toggling, a second display.

## 2026-12-24: window tiling (Windows tab, ⌃⌥T)

- User: arrange windows "like how the linux ricers do it" (no second monitor; Ngome beside another window).
- `TileLayout.swift` = pure geometry (Two side by side, Main + stack, Columns, Grid, Spiral; gaps; main window's share; known
  smallest widths). `Tiler.swift` = Accessibility: lists ordinary resizable windows on the current desktop, moves/resizes them,
  "Put back" restores the frames from before the first arrangement. `TilesTab.swift` = the tab (an icon in the strip).
- One click on a layout arranges once. "Keep tiled" / ⌃⌥T keeps arranging: AXObserver per app (new, closed, minimised, focus),
  space/app/screen changes. Dragging a tiled window onto another swaps them; dragging its edge sets the split (mouse-up decides;
  moves without a held button are ours and ignored). Everything is per screen; only the visible desktop is touched.
- Keys while tiling is on (registered only then): ⌃⌥ arrows focus, ⌃⌥⇧ arrows swap, ⌃⌥ − = share, ⌃⌥↩ main, ⌃⌥L next layout,
  ⌃⌥F leave the front app alone. `HotKeys` now has a signature per set, so two sets don't answer each other's ids.
- Left alone by default: Ableton Live, Traktor, ZUIA, System Settings, Calculator (`tileFloating`).
- All AX calls run on `kilele.tiler`; `_AXUIElementGetWindow` (private, via dlsym, falls back to matching frames).
- Tests, neither starts the notch: `Kilele --tile-check` (geometry, 5) and `open -n -g build/Kilele.app --args --tile-live-check LOG`
  (11; see-through windows of a helper process, no other app touched; launch with `open` so Kilele's own Accessibility grant
  applies). `--tile-shot PNG` draws the tab. All pass 2026-12-24.
- Installed in /Applications (previous copy: `build/Kilele-before-tiling.app`). Committed and pushed 2026-12-24, not released. **Not tried by hand:**
  tiling real apps, drag to swap, drag an edge, the keys, the border, a second display.
