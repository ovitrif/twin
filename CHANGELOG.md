# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- Add a docked macOS System Settings permission companion card (Local Network, Downloads folder, and Camera) that anchors beneath System Settings and auto-dismisses once granted, plus a Permissions section in Settings to grant Downloads folder and Local Network access upfront.
- Add per-capture Archive (hide from Recent captures without deleting files), compact icon-only row actions, and Today-first grouping with a "Show earlier" toggle and relative day headings (`Today`, `Yesterday`, `N days ago`, `Last week`).

### Fixed
- Automatically probe and restart a stalled iPhone Device Hub video stream (such as after auto-lock/unlock when touches keep working on a frozen screen) and reset `dmb-hid` across RTP stream/SSRC resets, reorder stalls, and RTCP BYE.
- Add an adaptive tinted scrim behind Twin Mirror's Liquid Glass capture bar, popovers, and saved toast so text and controls stay readable over bright windows and colorful icons.
- Move bundled `platform-tools` text files out of `Contents/Helpers/` so `Twin.app` code signing succeeds cleanly and passes strict bundle verification, and declare `NSDownloadsFolderUsageDescription` on `Twin Mirror.app`.

## [1.4.0] - 2026-12-15

### Added
- Wear OS watch support: pair a watch wirelessly by code or over USB, mirror its round display with mouse control, open it side by side with an Android phone, and configure dedicated Watch height and Watch title settings.
- First-class agent support for AI-assisted QA: Twin now gives AI agents direct control over your mirrored devices (Android phone, Wear OS watch, and iPhone) with a cyan touch indicator on screen, a human-versus-agent action trace, isolated QA sessions with logs and settled screenshots, live UI trees (`twin ui`), and reactive waiting (`twin wait`, `twin events`) so agents don't need polling on a timer when pairing with you, controlled by the "Agents control devices" setting (on by default).
- Holding `⌘` now peeks the bottom capture bar alongside the top title bar so capture controls stay reachable from anywhere in the window.
- Automatic wireless reconnect via Bonjour discovery ("Auto-reconnect wireless", on by default) with a compact link button to connect nearby or offline Wi-Fi Android phones and Wear OS watches, plus ADB server health checks and one-click Restart ADB.

### Changed
- Renamed the `Pair` tab to `Connect` ("Connect Android") with an overview for pairing Android phones and Wear OS watches over Wi-Fi, connecting nearby wireless devices, checking ADB and macOS Local Network health, and restarting ADB.
- Mirror window titles default to each connected device's own name when left empty, while preserving any custom title you set (including `Android`, `Watch`, or `iPhone`).
- Renamed Settings layout fields to "Phone height", "Watch height", and "Gap between screens", and replaced middot setup status text with larger bare checkmarks (green when ready, muted gray when missing) and right-aligned detail text.
- Added `watch` as a direct target for `twin shot` and `twin record`, saved baseline screenshots immediately on `twin session start`, auto-woke idle Wear OS displays before agent touch input, filtered out top-bar/watch clock ticks from screen-change watching, aligned trace timestamps to local time, and made session log tails auto-reconnect across brief USB or Wi-Fi drops.
- Cleaner iPhone session logs by default, with an app/extension process filter, a raw syslog option, and a 30-second notice if a filter matches no lines.

### Fixed
- Keep retrying iPhone Device Hub connections across transient USB approval, unlock, and socket drops instead of falling back permanently to legacy screen capture, and show when Twin is waiting for macOS USB approval.
- Prevent duplicate mirror windows by closing any untracked live `Twin Mirror` window holding the same device before opening a new one, and let Android mirror panes follow a device across USB and Wi-Fi reconnects instead of stranding a pane.
- Declare macOS Local Network usage and ADB Bonjour services in `Twin.app`'s `Info.plist` so wireless ADB stays permitted across app rebuilds.
- Keep the capture bar open when moving the pointer across the transparent cutout beside a round watch pane in Side by side.
- Prevent macOS App Nap from suspending Twin Mirror during recordings and show an amber paused state in the capture bar and outer ring when a recording is paused.

## [1.3.3] - 2026-12-08

### Changed
- Keep the Side by side header inactive when phones are mirroring in separate windows, showing it as active only when a real Side by side window is open.
- Automatically merge into one combined Side by side window (Android left, iPhone right) when one phone is already mirroring and you tap Play on the second phone or on Side by side, closing the solo window cleanly first.
- Make Mirror when connected work symmetrically for both Android and iPhone, auto-mirroring newly connected iPhones and promoting into one Side by side window when both phones connect.

## [1.3.2] - 2026-12-07

### Fixed
- Fix the single-phone capture bar layout so `Shot` and `Record` sit flush on the left with flexible space before `Captures` and settings instead of leaving empty left padding, while keeping two-phone and active-recording layouts centered.
- Debounce rapid target switches and atomically animate `CaptureRing` and the sliding target pill so switching between `Both`, `Android`, and `iPhone` stays smooth with no frame jumps.

## [1.3.1] - 2026-12-02

### Changed
- Upgrade Recent captures to a native glass popover where you can drag thumbnails straight into PRs, Slack, or Finder, or click `Show`, `Copy`, and in-place `Trim` on `.mp4` recordings, plus `Show All in Finder`.
- Replace the `•••` settings menu with a native glass Capture settings popover with animated toggles for `Show touches` and `Window frame`, a sliding `60 fps | 30 fps` selector, and a `Save to` folder picker.
- Polish the capture bar and device ring with smooth hover/press transitions, a sliding active pill across `Both` / `Android` / `iPhone`, and an animated concentric `CaptureRing`.

## [1.3.0] - 2026-12-01

### Added
- Screenshots and recordings from the mirror window via a floating glass capture bar (`⌘S` screenshot, `⌘R` record 60/30 fps H.264 MP4, `⌥⌘R` pause/resume, `⇧⌘C` recent captures), target selection, live touch dots, an outer red recording ring excluded from video, and a saved thumbnail toast with drag, Show, Copy, and in-place Trim.
- CLI capture commands (`twin shot` and `twin record start|stop`) with status and target selection so scripts and agents can capture from any running mirror window.

### Fixed
- Collapse a disconnected phone pane out of Side by side instead of leaving a frozen frame, automatically re-add Android when it reconnects, drop non-sync frames until the next keyframe after a decode hiccup, and restart stalled `dmb-hid` sessions after 5 seconds.

## [1.2.0] - 2026-11-23

### Added
- Share the Mac clipboard with both phones: two-way sync (`⌘V`, `⌘C`, `⌘X`, and phone copies back to the Mac) on Android, and `⌘V` pasting on iPhone.
- Enable QR pairing on Macs over Ethernet and add VoiceOver labels across controls.

### Fixed
- Keep the floating `⌘` title bar reliable and idle-friendly across rounded top corners, overlapping windows, top screen edges, and idle pointer states.
- Preserve dragged mirror sizes across rotations and pane toggles, keep windows within screen bounds, honor Always on top on single iPhone mirrors, and move keyboard focus when hiding a pane in Side by side.
- Harden mirroring and touch streams across scroll-to-click transitions, phone disconnects, USB replugs, iPhone framing, decode errors, and late `twin iphone ui` responses.
- Keep the menu bar app responsive by moving mirror lifecycle, Open at login, and Wi-Fi checks off the UI thread, preventing slow iPhone lookups from overwriting newer Android state, counting iPhones in the menu bar icon, and fixing Escape handling and Back to menu bar resizing.
- Improve wireless pairing, CLI, and installation: cancel unscanned pairing when hiding the popover, list iPhones without Xcode prompts, fall back to bundled `adb`, clean up `scrcpy` on watch exit, mask pairing codes in errors, and update a running `Twin.app` cleanly.

## [1.1.0] - 2026-11-06

### Added
- Redesign the menu bar popover with Devices, Pair, Logs, and Settings tabs, grouped cards, and brand logos for each phone.
- Add Open as window to run the same pages in a Mac window with a sidebar, reopening where you left it.
- Show each phone's OS version and list running iOS simulators beside Android emulators.
- Show a mirror's title bar above the phone while `⌘` is held and keep it open while moving to its buttons.
- Add `twin iphone ui` to list what is on the iPhone's screen for agents, with a Settings toggle to disable it.

### Fixed
- Keep a phone's size when turning sideways in Side by side, wait for Device Hub after an iPhone replug instead of falling back to screen capture, list Android phones without waiting for iPhones, and polish focus, keyboard, dialog, and hover behavior.

## [1.0.0] - 2026-11-04

### Added
- Mirror Android phones and iPhones on macOS, one at a time or side by side in one window, from the menu bar.
- Pair Android phones over Wi-Fi with a QR code and launch Android Virtual Devices.
- Show iPhones with their real status bar and live clicks, drags, scrolls, and typing through Xcode 27's Device Hub services (iOS 27+, Developer Mode).
- Bundle `adb` so Android phones need no extra setup, list iPhone and emulator prerequisites in Settings, and provide `install.sh` for the `twin` CLI and `Twin.app`.

[Unreleased]: https://github.com/ovitrif/twin/compare/v1.4.0...HEAD
[1.4.0]: https://github.com/ovitrif/twin/compare/v1.3.3...v1.4.0
[1.3.3]: https://github.com/ovitrif/twin/compare/v1.3.2...v1.3.3
[1.3.2]: https://github.com/ovitrif/twin/compare/v1.3.1...v1.3.2
[1.3.1]: https://github.com/ovitrif/twin/compare/v1.3.0...v1.3.1
[1.3.0]: https://github.com/ovitrif/twin/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/ovitrif/twin/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/ovitrif/twin/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/ovitrif/twin/releases/tag/v1.0.0
