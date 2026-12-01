# Earshot: one-pager

_Last updated: 2026-11-22. Read this first when picking the project back up. Keep it current._

## What it is
A small retro macOS recorder that records the audio other apps are playing
(a browser tab, a video player) to `.m4a` files, without the microphone. You
use it to save shows for language study in English, Russian, Armenian and
Mandarin. A separate Claude does the transcription, not the app.

## How it fits together
```
 Earshot.app (SwiftUI, SwiftPM)
   ├─ AppSources            lists running apps (ones playing sound first)
   ├─ SystemAudioRecorder   CATapDescription (one app + its helpers, or all)
   │     └─ private aggregate device ─► IO callback ─► serial queue
   │                                     └─ AVAudioFile AAC 128k ─► ~/Music/Earshot/<name>.m4a
   │     watchdog: if Core Audio stalls, rebuild the device, pad the gap with silence
   │     pause: drop buffers and shift the timeline, so a pause leaves no gap
   ├─ AudioCapturePermission  asks via private TCCAccessRequest
   └─ RecorderPanel / VUMeter / MenuBarGlyph   retro UI, menu-bar timer
```
- **No database.** The output is just files in `~/Music/Earshot`. An existing
  file is never overwritten.
- It needs **System Audio Recording Only** permission. That permission is tied
  to the app's signature, so always build with a stable signing identity.

## Run / deploy
- `./build_app.sh --install` signs with your Apple Development certificate and
  replaces `/Applications/Earshot.app`.
- Needs macOS 26 or later and Swift 6.2.
- Don't make test recordings against your real install: they take the name
  you typed and drop files into `~/Music/Earshot`.

## Status (2026-11-22)
- Installed and in real use since 2026-11-17 (2 commits).

## Next steps
- Nothing planned. Don't add in-app transcription unless asked: Apple's
  speech recognition has no Russian or Armenian.

## Where things are
`README.md` (features, permissions, how it works) ·
`Sources/Earshot/SystemAudioRecorder.swift` (the core) · `build_app.sh`
