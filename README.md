# Twin

Your Android phone and your iPhone on your Mac, one at a time or side by side in one
window, from a play button in the menu bar. Pair Android phones over Wi-Fi with a QR code,
mirror and drive them with your mouse and keyboard, and launch Android Virtual Devices,
without remembering SDK commands. Nothing is installed on either phone.

<p align="center">
  <img src="assets/popover.webp" alt="Twin's menu bar popover moving between its device list, QR pairing and settings pages" width="420">
</p>

- **Android:** Twin wraps Android's wireless debugging flow behind a QR code. Scan it
  with your phone and Twin handles mDNS discovery, `adb pair`, `adb connect`, and
  reconnects, then mirrors the phone with [scrcpy](https://github.com/Genymobile/scrcpy).
- **iPhone:** on iOS 27 with Developer Mode, Twin mirrors a USB-connected iPhone through
  the Device Hub services Xcode uses, so its screen keeps its real status bar and clicks,
  drags, scrolls and typing reach it live.
- **Side by side:** with both connected, one play button shows the two phones in one
  window that moves as one; each phone can also open or hide on its own.

Twin runs on Apple silicon Macs; the `twin` CLI also runs on Linux, for Android. More at
[ovitrif.com/apps/twin](https://ovitrif.com/apps/twin/) and
[releases](https://ovitrif.com/apps/twin/releases/).

## Install

```sh
curl -fsSL https://github.com/ovitrif/twin/releases/latest/download/install.sh | sh
```

Pin a release or choose the install directory:

```sh
curl -fsSL https://github.com/ovitrif/twin/releases/latest/download/install.sh | \
  TWIN_INSTALL_TAG=vX.Y.Z TWIN_INSTALL_DIR="$HOME/.local/bin" sh
```

`install.sh` verifies checksums, installs or updates the `twin` CLI and (on macOS) `Twin.app`
into `/Applications`, and clears Gatekeeper quarantine — recommended on macOS, since release
builds aren't Apple-notarized.

What Twin needs, which its Settings check under Setup:

- **Android phones:** nothing more. Twin.app brings its own `adb`; the phone needs
  Android 11+ with developer options on, on the same Wi-Fi network as your Mac (or USB).
- **iPhones:** Xcode 27 from the App Store, opened once (it sets up the phone's developer
  services), and an iPhone on USB, on iOS 27+ with Developer Mode on, that trusts this Mac.
- **Emulators (optional):** the Android SDK Emulator, from Android Studio; deleting them
  needs its Command-Line Tools (`avdmanager`).
- **The `twin` CLI's own mirror (optional):** `scrcpy` on your PATH (`brew install scrcpy`).

## Menu bar app

```sh
twin app
```

Twin's icon appears in the menu bar. Left-click toggles the popover, with four pages
under its title: Devices, Pair, Logs and Settings.

- **Devices** lists your phones under Physical, each with its Android or iOS version,
  how it is connected (Wi-Fi or USB) and a play button; with Side by side on, the first
  Android phone and iPhone share one more button that opens both in one window. Under
  Virtual are your Android emulators, to start, stop or delete (a stopped one, after
  confirmation), and the iOS simulators that are running, to show or shut down.
- **Pair** shows a QR code to pair an Android phone over Wi-Fi.
- **Open as window**, under the list, turns the popover into a normal window with a
  sidebar, in the Dock and the app switcher; Back to menu bar, or closing it, folds it
  away again. Twin opens the way you left it.

Right-click (or control-click) the icon for Show, Pair, Refresh, and Quit. The popover works
from the keyboard: Tab moves between controls, Return or Space activates the focused one,
Escape closes the popover, and ← / → step through the pages in order.

Twin.app holds the menu bar app, `Twin Mirror.app` (every mirror window: an Android phone,
an iPhone, or both side by side) and Google's `adb` under `Contents/Helpers`. Twin uses your
own `adb` when you have one installed, so one adb server serves both.

## CLI

```sh
twin
```

Running `twin` with no arguments checks ADB, shows a QR code, and guides the phone from
`Developer options -> Wireless debugging -> Pair device with QR code` to a connected
device, with live waits, retries, and manual IP:port fallbacks when discovery misbehaves.
Once connected it offers to start scrcpy.

Useful commands and flags:

```sh
twin status --json       # ADB, scrcpy, Android phones and iPhones, for scripts and UIs
twin reset-adb           # kill and restart the local ADB server
twin completions zsh     # print zsh completions
twin app                 # launch the menu bar app
twin --connect-only      # pair and connect without the scrcpy menu
twin --background        # start scrcpy detached and exit
twin --foreground        # start scrcpy and wait until it exits
twin --stable            # scrcpy + keepalive watch + reconnects + Wi-Fi diagnostics
twin --watch --wifi-doctor
twin --timeout 120       # wait longer than the 60-second default
twin --device-serial SERIAL --background
twin --window-title "Android" --window-height 1071
twin --plain-window --always-on-top
twin --adb /path/to/adb --scrcpy /path/to/scrcpy
twin iphone status       # iPhones on USB
twin iphone mirror       # mirror the first one; --udid picks another
twin iphone devices --serial SERIAL   # that Android phone beside the iPhone
twin iphone ui --json    # what is on the iPhone's screen, for agents
twin shot [both|android|iphone]          # screenshot the open mirror window; prints the PNG's path
twin record start|stop [both|android|iphone]   # record it; stop prints the MP4's path
twin ui [android|watch|iphone] [--json] [--diff]   # live UI hierarchy (Android, Wear OS, iPhone)
twin tap <device> <x> <y> [--hold MS]              # tap via Twin Mirror (0..1 or pixels; no WDA on iOS)
twin swipe <device> <x1> <y1> <x2> <y2> [--ms MS]  # swipe via Twin Mirror
twin type <device> <text>                          # type into the mirrored device
twin key <device> <enter|backspace|...>            # send a navigation/control key
twin button <device> <home|back|lock>              # press a hardware button
twin session start [name]                          # start a QA session under ~/.local/state/twin/sessions/
twin session stop|status|list                      # stop, inspect, or list QA sessions
twin wait [--device D] [--for screen|log|action] [--match PAT]  # block until a screen settles or log matches
twin trace [--since 60s] [--actor human|agent]     # chronological human + agent actions and screen changes
twin logs [device] [--tail 80] [--match PAT]       # read session device logs
twin events [--follow]                             # stream NDJSON events
```

The `twin` CLI mirrors with `scrcpy` from your PATH: borderless at 480x1071 with
`--stay-awake` and no audio by default; pass `--plain-window` for scrcpy's regular decorated
window. The menu bar app needs no scrcpy: its mirrors run scrcpy's server on the phone and
draw it in Twin Mirror. It stores its settings in `~/.config/twin/config.toml`.

## iPhone mirroring

The iPhone's screen and touch travel over one Device Hub session through `dmb-hid`: an
H.265 stream of the screen and CoreDevice's HID service for touch, the services Xcode 27's
Device Hub uses. These are private, reverse-engineered services, so an iOS update can
break them. Before iOS 27 Twin falls back to QuickTime's capture path, view-only, which
asks once for camera access.

In the window:

- Click, drag and scroll to touch the phone; type to type into it.
- ⌘V pastes your Mac clipboard onto either phone; on Android, ⌘C / ⌘X and text copied on the
  phone sync back to your Mac clipboard.
- ⌘H goes home, ⌘L locks, ⌘B or right-click goes back on Android, ⌘W closes the mirror.
- Hold ⌘ to see the title bar; ⌘ + drag anywhere moves the window.
- Drag any edge of the phone's outline to resize; the window keeps the phone's aspect and
  turns with it.

## Screenshots and recordings

Point at a mirror window and a glass bar shows under the phones:

- Pick what to capture: both phones, or one (Pixel or iPhone). Right after choosing, a click
  on a phone picks it instead of tapping it.
- Shot (⌘S) saves a PNG; Record (⌘R) records an MP4 (H.264, the phones' own resolution,
  60 or 30 fps), with Pause (⌥⌘R) and Stop. A red ring outside the phones shows what
  records; it is never in the video.
- Captures (⇧⌘C) lists recent captures; ⌥ shows one in Finder. The settings menu (…) turns
  on the window frame and shadow, turns off touches in recordings, picks the folder and
  the frame rate.
- Each capture drops a thumbnail under the bar: drag it into a PR or Slack, or Show, Copy
  or Trim it.

Captures come from the frames Twin already shows, so they need no screen recording
permission and stay sharp at the phones' resolution. They go to
`~/Downloads/qa/<yyyy-MM-dd>/` as `HH.mm.ss both.png` or `HH.mm.ss iphone.mp4`.

`twin shot` and `twin record` do the same from a terminal or an agent, through the open
mirror window: `twin shot iphone`, `twin record start`, then `twin record stop` prints the
saved file. `pixel` names the Android phone too.

## Agent support & AI-assisted QA

Twin gives AI agents direct, first-class access to the physical Android phones, Wear OS watches, and iPhones open in Twin Mirror — no WebDriverAgent on iOS and no blind 15–30 second polling loops:

- **Control with visual feedback:** `twin tap`, `swipe`, `type`, `key`, and `button` route through the mirror's live input pipes (scrcpy on Android/Wear OS, CoreDevice HID on iOS). Every agent tap or swipe flashes a cyan touch indicator on the mirror window and logs as `actor: "agent"`, while your own clicks and typing log as `actor: "human"`. Toggle **Agents control devices** in Settings (on by default).
- **Unified UI inspection:** `twin ui [android|watch|iphone] --json` returns the live UI tree — Android/Wear OS via `uiautomator` with tap-ready coordinates and `--diff`, and iPhone via CoreDevice's accessibility inspector (`Agents read the iPhone` in Settings).
- **QA sessions & reactive watching:** Twin Mirror continuously tracks settled visual screen changes and actions into `~/.local/state/twin/sessions/live/`. Run `twin session start <name>` to isolate a QA run in its own timestamped subfolder with automatic device log tails (`logs/<device>.log`), settled screenshots (`screens/`), and `events.jsonl`. Use `twin wait` to wake up as soon as a screen settles or a log pattern hits, and `twin trace --since 60s` to review exactly what you or the agent did.
- **Agent skill:** Install the reusable `twin` skill from [ovitrif/ostack](https://github.com/ovitrif/ostack):

```sh
npx skills add ovitrif/ostack --skill twin -g
```

### Open ideas / TODO
- [ ] `twin mcp`: optional thin MCP server exposing the same CLI device-control, UI, trace, and reactive-watch actions as MCP tools/resources when needed.

## Build from source

```sh
git clone https://github.com/ovitrif/twin.git
cd twin
cargo build --release            # target/release/twin and target/release/twin-app
scripts/bundle-app.sh            # target/bundle/Twin.app, with Twin Mirror (needs Xcode) and adb
(cd apple && swift test)         # Twin Mirror's tests
```

The Rust workspace has three crates: `twin-core` (ADB, scrcpy, QR, and Bonjour logic),
`twin` (the CLI), and `twin-app` (the menu bar app, built from the design in `DESIGN.pen`).
`apple/` holds Twin Mirror, the Swift app that draws every mirror window (with a Swift
port of scrcpy's client for Android),
its `dmb` helper CLI, and `apple/hid` (`dmb-hid`, on
[idevice](https://github.com/jkcoxson/idevice)), which carries the iPhone's screen and
touch.

## License

MIT. Bundled [Inter](https://rsms.me/inter/) font is licensed under the SIL OFL 1.1;
icons are [Phosphor](https://phosphoricons.com/) (MIT); Twin's cast mark is
[theSVG](https://thesvg.org)'s Cast icon (MIT). scrcpy and its server are Apache-2.0.
