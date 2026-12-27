<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Shutter app icon">
</p>

<h1 align="center">Shutter</h1>

<p align="center">
  Instant replay for your Mac.<br>
  Something great just happened? Press a key, and the last two minutes are saved.
</p>

<p align="center">
  <a href="https://github.com/Thomasigner/Shutter/releases/latest"><img src="https://img.shields.io/github/v/release/Thomasigner/Shutter?label=release" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-black" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Swift-6-orange" alt="Swift 6">
</p>

---

Shutter sits quietly in your menu bar and keeps a rolling replay of your screen. Nothing is
written to disk while it does. When you pull off the play of the match, catch a bug in the act,
or just want to keep the moment that went by, press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>S</kbd> and
Shutter saves what just happened as a clip. You don't have to remember to start recording first.

Then you can trim it, cut out the boring bit in the middle, crop it to a square for sharing, drop
a caption on top, and export it, all without leaving the app.

It's built from the ground up for macOS with Swift, SwiftUI, ScreenCaptureKit and AVFoundation.
No Electron, no background services, no account, no uploads. Your recordings never leave your Mac.

## Features

**Instant replay**
- Rolling replay buffer from 30 seconds up to 10 minutes, kept in memory
- Save the last 30, 60, 90 or 120 seconds, or the whole buffer
- 1080p or 1440p, 30 or 60 fps, H.264 or HEVC, hardware encoded
- System audio and microphone, each optional, mixed into one track
- Record a whole display, a single app, or one window (even when it's covered)
- Saving never interrupts the buffer, and saving twice in a row gives you two clips
- Game Mode: buffer only while a game is running, and stop on its own afterwards
- Drop markers with a shortcut while you play, then jump straight to them in the editor
- Clips are named after the game or app you were using

**Works the way a utility should**
- Lives in the menu bar, with a compact popover for status and one-click saving
- Global shortcuts that work in any app, including fullscreen games, with no extra permissions
- A small confirmation the moment you save, shown over fullscreen apps too
- Pauses while your Mac sleeps or the screen turns off, and picks up on its own afterwards
- Optional Discord status that shows the game you're playing, with your own title, text and icon
  (needs a free Discord Application ID)
- Updates itself: new versions are checked daily, verified, and installed with one click
- Copes with displays being plugged in or removed, closed windows, and permission changes

**Clip library**
- Grid of everything you've saved, with thumbnails, duration, resolution and date
- Play clips right in the app
- Rename, favorite, search and sort; select several at once
- Show in Finder, share, or save a copy anywhere
- Copy for Discord (fits your upload limit) or Copy for X (fits the 2:20 limit), ready to paste
- Deleting moves files to the Trash, so nothing is ever lost by accident

**Editor**
- Timeline with a thumbnail strip, playhead and frame stepping
- Trim with drag handles, split at the playhead, and remove the parts you don't want
- Crop freely or to 16:9, 1:1, 9:16, 4:3 or 21:9, or type exact pixel sizes
- Text overlays with font, size, color, alignment, shadow, position and timing
- Separate volume for game audio and your microphone
- What you see in the preview is exactly what gets exported
- Export at original size, 1080p or 1440p, as H.264 or HEVC
- Edits are non-destructive and saved with the clip. The original file is never touched.

## Requirements

- macOS 26 or later
- Apple silicon or Intel Mac with hardware video encoding (every Mac that runs macOS 26 has it)

## Installing

Download **Shutter.zip** from the [latest release](https://github.com/Thomasigner/Shutter/releases/latest),
unzip it and drag **Shutter** into your Applications folder.

This build isn't notarized by Apple yet, so the first time you open it macOS will say it can't
verify the developer. Open **System Settings › Privacy & Security**, scroll down, and click
**Open Anyway** next to the message about Shutter. You only need to do this once.

You can also build it yourself; see [Building from source](#building-from-source).

## Getting started

The first time Shutter opens, it walks you through setup:

1. **Screen & System Audio Recording.** macOS asks before any app can see your screen. Shutter
   needs this for the replay buffer. Turn Shutter on in System Settings, then come back.
2. **Microphone** (optional). Only if you want your voice in clips.
3. **Your save shortcut.** That's it. Shutter starts buffering, and you can close the window.

From then on, Shutter is in the menu bar. Click its icon to see what's buffered and save a clip,
or just press the shortcut from wherever you are.

### Default shortcuts

| Action | Shortcut |
| --- | --- |
| Save instant replay | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>S</kbd> |
| Start or stop the replay buffer | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>R</kbd> |
| Open Shutter | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>O</kbd> |
| Open the clip library | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>L</kbd> |
| Add a marker | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>M</kbd> |

Change any of them in **Settings › Shortcuts**. Shutter tells you if a combination is already
taken by another action, by macOS, or by another app.

## Privacy

Recordings never leave your Mac. They're kept in memory until you save, then written to
`~/Movies/Shutter`. The only network request Shutter makes on its own is a once-a-day check of this
repository's latest release on GitHub, which you can turn off in **Settings › General**.

The Discord status is off unless you turn it on. When it's on, Shutter gives the Discord app on
your Mac the name of the game you're playing, when you started, and the text and icon you chose,
and Discord shows them to whoever can see your profile. Clips and recordings are never part of
it. Opening **Settings › Discord** loads the icon in the preview from the internet. Clip details live in `~/Library/Application Support/Shutter`. While
Shutter is buffering, macOS shows its usual screen recording indicator in the menu bar, so you
always know when capture is on. Turning the buffer off also throws away anything that was
buffered.

## Good to know

- **Memory use.** The replay buffer lives in RAM so your SSD isn't being written to all day. The
  Recording page shows the most it can use for your settings (about 220 MB for two minutes at
  1080p60). Fast-moving games get close to that; desktop work uses a fraction of it.
- **Shortcuts and password fields.** While a password field or an app with Secure Keyboard Entry
  turned on is focused, macOS doesn't deliver global shortcuts to any app. Switch away and they
  work again.
- **Clip length.** A clip may start up to a second earlier than you asked for, so it can begin
  cleanly on a keyframe without re-encoding.
- **Storage limits.** Automatic cleanup is off by default. If you turn it on, Shutter moves the
  oldest clips to the Trash once you go over your limit, never touches favorites, and tells you
  each time it happens.

## Building from source

You'll need Xcode 27 or later.

```bash
git clone https://github.com/Thomasigner/Shutter.git
cd Shutter
open Shutter.xcodeproj
```

Then run the **Shutter** scheme. Or from the terminal:

```bash
xcodebuild -project Shutter.xcodeproj -scheme Shutter -configuration Release build
```

The project is set up to sign "to run locally", so it builds on any Mac without a developer
account. macOS ties the Screen Recording permission to the app's signature, though, and that
signature changes with every local build, so you'll be asked to allow Screen Recording again
after rebuilding. Setting your own team under **Signing & Capabilities** avoids that.

### Tests

```bash
xcodebuild -project Shutter.xcodeproj -scheme Shutter test
```

The suite covers the replay buffer and clip writer using the real hardware encoder, audio
mixing, every editor operation through to exported files, the library and its persistence,
settings migration, and shortcut registration. Tests that need live screen capture run only when
the test runner has Screen Recording permission.

Debug builds also include a self-test that drives the real capture pipeline end to end: start,
back-to-back saves, restarts, sleep and wake, display changes, quitting mid-save, and an
optional long soak.

```bash
Shutter.app/Contents/MacOS/Shutter --selftest /tmp/shutter-selftest
```

## How it works

The short version: frames from ScreenCaptureKit go straight into the hardware encoder, and the
compressed video is kept in a ring buffer in memory alongside the audio. When you save, Shutter
takes a snapshot of the last N seconds and writes it to an MP4 without re-encoding, while the
buffer keeps running. The editor builds an AVFoundation composition with a Core Image compositor,
and the same composition drives both the preview and the export.

The long version, including why Apple's built-in clip buffering (capped at 15 seconds) wasn't
enough, and how restarts, sleep, display changes and failures are handled, is in
[ARCHITECTURE.md](ARCHITECTURE.md).

## Project layout

```
Shutter/
  App/           App lifecycle, main window, menus, save confirmation
  Recording/     Capture, encoder, replay buffer, clip writer
  Library/       Clip storage, thumbnails, disk usage
  Editor/        Edit model, composition, text rendering, export
  Hotkeys/       Global shortcuts
  Permissions/   Screen Recording and microphone access
  MenuBar/       Menu bar item and popover
  Discord/       Optional status shown in Discord
  Updates/       Checking, verifying and installing new versions
  UI/            SwiftUI views
ShutterTests/    Unit and integration tests
```

## Releasing

Releases are signed twice. The app itself is code-signed with a stable certificate ("Shutter
Release", in the login keychain; override with `SHUTTER_SIGNING_IDENTITY`), because macOS ties
Screen Recording and microphone permission to the signature and an ad-hoc signature changes with
every build. The zip is also signed so the built-in updater can trust it. `scripts/release.sh 1.2.0 notes.md`
builds a Release copy, zips it, signs the zip with the Ed25519 key in
`~/.config/shutter/update-signing-key`, and publishes `Shutter.zip` and `Shutter.zip.sig` on
GitHub. Every release needs both files, or the updater won't offer it.

## Contributing

Bug reports and pull requests are welcome. If something misbehaves, please include your macOS
version, your Mac model, and what you were recording. Shutter logs to the unified log under the
subsystem `dev.shutter.Shutter`, and those lines help a lot:

```bash
/usr/bin/log show --last 10m --predicate 'subsystem == "dev.shutter.Shutter"'
```
