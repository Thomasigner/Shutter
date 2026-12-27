# Shutter — Architecture

Shutter is a menu bar instant-replay recorder for macOS 26+ (built against the macOS 27 SDK).
This document explains the decisions behind the recording engine first, because everything
else depends on it being right.

## 1. Replay buffer

### Options considered

| Approach | Why not |
| --- | --- |
| `SCClipBufferingOutput` (new in macOS 27) | Apple's own clip buffer. Hard limit of **15 seconds** per export, so it cannot produce 30–120 s replays. |
| `SCRecordingOutput` / one long `AVAssetWriter` file | Writes the whole session to disk forever, then has to cut. Unbounded disk use and the file is not finalized (not readable) until the writer stops. |
| Rolling segment files (N-second `.mp4` chunks, delete old ones) | Constant file churn: creates and deletes a file every few seconds, every chunk boundary needs a writer restart, and clips straddle segments that may still be open. Explicitly what we were asked to avoid. |
| **Encoded in-memory ring buffer** (chosen) | See below. |

### Chosen design: compressed samples in memory, written only on save

```
SCStream ──(420v CVPixelBuffer)──▶ VideoEncoder (VTCompressionSession, HW H.264/HEVC)
   │                                        │ compressed CMSampleBuffer (self-contained)
   │                                        ▼
   ├──(Float32 PCM, system audio)──▶ AudioTap ──▶ ReplayBuffer  (lock-protected ring)
   └──(PCM, microphone)──────────▶ AudioTap ──▶     │  video: [EncodedFrame], GOP-aligned
                                                     │  audio: [PCMChunk] per track (Int16)
                                         save ──▶ snapshot(last N s) ──▶ ClipWriter
                                                                         AVAssetWriter
                                                                         video: passthrough
                                                                         audio: mix → AAC
```

* **Video** frames are hardware-encoded immediately (VideoToolbox, real-time mode, no B-frames,
  keyframe at most every 1 s). The encoder's output samples own their data in a `CMBlockBuffer`, so
  holding them doesn't pin ScreenCaptureKit's IOSurface pool. Memory is the encoded bitrate × buffer
  length: 1080p60 at 12 Mbps is about 180 MB for 120 s. The Recording page shows the estimate for
  the current settings, so the user can see what a 10-minute buffer costs.
* **Trimming** happens on GOP boundaries: once the second-oldest keyframe is older than the buffer
  length, everything before it is dropped. The buffer always starts on a keyframe, so any snapshot
  can be written without re-encoding.
* **Audio** is kept as 16-bit PCM per track (system audio and microphone are separate tracks). On
  save the two tracks are put on one timeline by timestamp, resampled to 48 kHz stereo if the mic
  runs at another rate, mixed, and AAC-encoded by the writer. 120 s of stereo 48 kHz is 23 MB, and
  encoding it takes a fraction of a second.
* **Saving** takes a snapshot under the lock: an array copy of references, which takes microseconds.
  The writer then runs on a background task while capture keeps appending to the live buffer.
  Saving never stops the stream, and a save in flight can't be corrupted by new frames because it
  holds its own immutable references. Saves are serialized by the `ReplayRecorder` actor. Pressing
  the hotkey twice quickly gives two independent clips.
* **Clip boundaries**: the clip starts at the latest keyframe at or before `now - duration`
  (so it is ≤1 s longer than asked). If the screen was static and that keyframe is much older, the
  writer starts the session at the exact cut time and an edit list hides the lead-in. The clip ends
  at the moment the hotkey was pressed, not at the last frame, so a static screen still gives the
  full duration.
* **Disk writes**: zero while buffering. One sequential write per saved clip, to a hidden temp
  file in the clips folder that is atomically renamed when finished. A crash mid-save never leaves a
  half-written file in the library.

### Lifecycle and failure handling

`ReplayRecorder` (an actor) owns the single capture session. Every lifecycle transition (start,
stop, reconfigure, restart after error, sleep, wake, display change, permission loss) goes
through it, so two capture sessions can never exist at once and a restart can't race a save.

| Event | Response |
| --- | --- |
| Settings change (resolution, fps, source, audio) | Stream restarted with new configuration. If the encoder's format changes, the old buffer is discarded, because passthrough can't mix formats. |
| `SCStreamDelegate` error / stream stopped | Restart with exponential backoff (1, 2, 4… up to 30 s). The state shows the error and the menu bar icon turns to the warning symbol. |
| Screen Recording permission revoked | Detected via the stream error and `CGPreflightScreenCaptureAccess`. State becomes `.permissionDenied`. Polling resumes capture as soon as permission comes back. |
| System sleep | Stream stopped on `willSleep`, restarted on `didWake`. |
| Display sleep (screen turns off while idle) | Treated as a pause, not a failure: state becomes "Paused while the screen is off", the buffer is kept, and capture restarts as soon as `screensDidWake` fires. |
| Display added or removed / resolution change | Stream reconfigured. If the chosen display is gone, it falls back to the main display. |
| Captured window or app closes | Falls back to the display, with a visible notice. |
| Low disk space | Save refused before writing if free space < estimated clip size + 500 MB; error surfaced in UI and as a notification. |
| App quit | Stream stopped off the main thread and in-flight saves awaited, with a hard 20 s cap so quitting can never hang. Only one copy of Shutter runs at a time; relaunching waits for the old process to exit first. |

## 2. Global shortcuts

Carbon's `RegisterEventHotKey` is still the supported way to register system-wide hotkeys on
macOS. It:

* works while another app (including a fullscreen game) is frontmost,
* needs **no Accessibility or Input Monitoring permission** (unlike `CGEventTap` or
  `NSEvent.addGlobalMonitorForEvents`, which can also only observe, not consume),
* consumes the keystroke, so the game doesn't also receive it.

Limitations: while any app has *Secure Keyboard Entry* active (password fields, some terminals),
macOS doesn't deliver hotkeys to anyone. Fn-only keys aren't registrable. Conflicts are detected
against Shutter's own bindings, against the system's symbolic hotkeys (`CopySymbolicHotKeys`), and
against other apps (`eventHotKeyExistsErr` from registration).

## 3. Library and persistence

`ClipStore` (main-actor, `@Observable`) holds clip metadata, persisted as one JSON document written
atomically (`Data.write(options: .atomic)`) in `~/Library/Application Support/Shutter/`. Why not
SwiftData: the schema is one flat entity with a few hundred rows, and an atomic JSON file is easy to
inspect and back up. It also has no migration machinery to fail on launch, and tests can point it
at a temp directory. Edit projects are stored inline on the clip record.

Deletion moves the video to the Trash (recoverable) and deletes only files Shutter generated
(the thumbnail at a path derived from the clip ID, inside Shutter's own support folder). Before
touching any path it verifies the path is the clip's recorded file.

Automatic cleanup is **off by default**. When the user enables it, it applies a maximum storage
size, skips favorites and clips with edits, moves files to the Trash rather than deleting them,
and reports what it removed.

## 4. Editor

Non-destructive. The edit state (`EditProject`) is a value type stored with the clip:

* `segments`: ordered list of kept source time ranges (trim adjusts the outer edges, split cuts a
  segment in two, delete removes one),
* `crop`: normalized rect,
* `texts`: overlays with font, size, color, alignment, normalized position, and start/end on the
  output timeline.

`CompositionBuilder` turns a project into an `AVMutableComposition` (segments concatenated) plus a
Core Image video composition that crops and draws text. **The same composition drives the preview
`AVPlayerItem` and the export**, so the preview is exactly what gets exported. Export uses
`AVAssetExportSession` (hardware H.264/HEVC) to a new file. The source clip is opened read-only and
never written.

## 5. Audio tracks

The first audio track of every clip is the mix of everything captured, so any player plays the
right thing. When both system audio and the microphone were captured, each is also stored as its
own track after the mix, marked disabled so players ignore it. The editor and the share presets
use only those separate tracks (never the mix as well), with a volume for each through an
`AVAudioMix`, and write a fresh mix.

## 6. Updates

The app asks GitHub for the latest release once a day. A release is offered only if its version
is newer and it carries both `Shutter.zip` and `Shutter.zip.sig`. Installing downloads both,
checks the Ed25519 signature against the public key built into the app, unzips, checks the
bundle identifier and version, moves the running copy to the Trash and the new one into its
place (putting the old one back if that fails), then relaunches once the old process has exited.
It waits while a clip is being saved or an export is running.

## 7. Discord status

`GameDetector` names the running game from its app, its Steam folder, or for Minecraft: Java
Edition the arguments of its `java` process. `DiscordPresence` turns that and the user's settings
into an activity and `DiscordClient` sends it to the Discord app over its local socket
(`discord-ipc-0` to `-9` in the temporary folder). There is no login or token. The activity is
sent again every 20 seconds, which brings it back if Discord is restarted, and Discord removes it
when the socket closes.

## 8. Module map

```
App/          AppDelegate, AppModel (composition root), WindowManager, MainMenu
Core/         Log, ShutterError, Settings, Formatting
Recording/    ReplayRecorder (actor), CaptureSession (SCStream), VideoEncoder,
              AudioTap, ReplayBuffer, ClipWriter, CaptureSources, StreamGeometry
Library/      Clip, ClipStore, ClipLibrary (save/delete/rename), ThumbnailGenerator, StorageMonitor
Editor/       EditProject, CompositionBuilder, TextRenderer, VideoExporter
Hotkeys/      KeyCombo, HotkeyManager, SystemShortcuts
Permissions/  PermissionManager
MenuBar/      MenuBarController, MenuBarPopover
Discord/      DiscordSettings, DiscordActivity, DiscordClient, DiscordPresence
Updates/      AppVersion, UpdateFeed, UpdateInstaller, Updater
UI/           Main window (sidebar), Library, Player, Editor, Recording, Settings, Onboarding
```

The recording engine has no UI dependencies. UI observes `RecorderStatus`, a main-actor
`@Observable` mirror that the actor updates.
