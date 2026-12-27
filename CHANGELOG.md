# Changelog

## 1.2.0 — December 2026

### New
- **Discord status.** Shutter can show the game you're playing on your Discord profile, with its
  artwork and time played. It's off by default. Choose the title, text and icon in Settings ›
  Discord. It needs the Application ID of a Discord application, which is free to create.

### Improved
- Games are recognized by their real names, including Roblox, League of Legends and Minecraft:
  Java Edition. Launchers and Roblox Studio no longer count as games in Game Mode.

## 1.1.3 — December 2026

### Fixed
- **"Needs permission" even though Shutter is allowed.** macOS keeps a permission entry tied to
  the signature of the version you first allowed, and switching it off and on doesn't refresh it.
  The new **Reset and Ask Again** button (in Recording, the menu bar, setup and Settings ›
  Permissions) clears Shutter's own entry and asks again.
- **Running from Downloads.** When Shutter is opened from a download, macOS runs it from a hidden
  read-only copy where it can't update itself. Shutter now offers to move itself into Applications.


## 1.1.2 — December 2026

### Fixed
- Screen Recording and microphone permission no longer get lost when Shutter updates. macOS ties
  those permissions to the app's signature, and earlier builds had a signature that changed with
  every version, so after an update System Settings still showed Shutter as allowed while macOS
  ignored it. Releases are now signed with a stable certificate.
- When permission is missing, Shutter explains how to reset an entry that looks on but isn't.


## 1.1.1 — December 2026

### Fixed
- Undo and Redo in the editor now include adding and removing markers.
- Release notes in the update window no longer show formatting tags.


## 1.1.0 — December 2026

### New
- **Game Mode.** Shutter can buffer only while you're playing. It recognizes games by their App
  Store category or by living in a Steam, Epic or GOG library, and you can add or exclude apps
  yourself. Buffering stops a minute after the last game quits.
- **Markers.** Press ⌃⌥M while playing to bookmark a moment. Markers are saved with the clip and
  show on the editor's timeline, where `[` and `]` jump between them and `M` adds more.
- **Separate game and microphone audio.** Clips that record both now keep each as its own track
  alongside the normal mix, and the editor has separate volume sliders for them (0–200%, with mute).
- **Copy for Discord and Copy for X.** One click makes a version that fits the platform, under
  your Discord upload limit or within X's 2:20, and puts it on the clipboard ready to paste.
- **Clips named after what you were doing**, like "Hollow Knight 2026-12-18 at 21.42.10".
- **Automatic updates.** Shutter checks GitHub once a day and can install new versions itself.
  Every update is signed, and Shutter refuses any download whose signature doesn't match.

### Improved
- Shutter pauses while the screen is off instead of reporting a capture error, and resumes as
  soon as it wakes.
- Long buffers use much less CPU: the cost of buffering audio no longer grows with buffer length.


## 1.0.1 — December 18, 2026

### Fixed
- Choosing "Already allowed? Relaunch Shutter" during setup could leave two copies of Shutter
  running, because the old copy never finished quitting. Shutter now quits completely before it
  reopens.
- Quitting could hang if it was triggered from certain places in the app. Quitting now always
  completes, and never waits more than 20 seconds for an unfinished save.
- Opening Shutter while it's already running now brings up the existing window instead of
  starting a second copy.

## 1.0.0 — December 18, 2026

The first release of Shutter.

### Instant replay
- Rolling replay buffer, 30 seconds to 10 minutes, kept in memory and written to disk only when
  you save.
- Save the last 30, 60, 90 or 120 seconds, or the entire buffer, from the menu bar, the main
  window, or a global shortcut.
- 1080p and 1440p capture at 30 or 60 fps, hardware-encoded H.264 or HEVC, with Standard and High
  quality.
- System audio and microphone capture, each optional, with microphone input selection and volume.
- Capture a display, a single app, or a single window.
- Saving runs alongside the buffer; consecutive saves produce separate, complete clips.
- Automatic recovery from display changes, closed windows, sleep and wake, screen sleep, capture
  errors and permission changes.

### Library
- Clip grid with thumbnails, duration, resolution, frame rate and date.
- Built-in player.
- Rename (the file is renamed too), favorite, search, sort and multi-select.
- Show in Finder, share, save a copy, and move to Trash.
- Optional storage limit that moves the oldest clips to the Trash, never touching favorites.

### Editor
- Timeline with thumbnail strip, playhead, frame stepping and keyboard shortcuts.
- Trim, split and remove sections; remaining sections are joined on export.
- Crop with aspect presets or exact pixel sizes.
- Text overlays with font, size, color, alignment, shadow, position and timing.
- Export to original, 1080p or 1440p as H.264 or HEVC; exports can be added to the library.
- Non-destructive: edits are saved with the clip and the original is never modified.

### App
- Menu bar item with status icon and popover.
- Configurable global shortcuts with conflict detection.
- Guided first-run setup for Screen Recording and microphone access.
- Settings for launch at login, Dock icon, save feedback, storage, export defaults and permissions.
