# Phono (formerly Earshot): one-pager

_Last updated: 2026-12-13. Read this first when picking the project back up. Keep it current._

## What it is
A small retro macOS recorder that records the audio other apps are playing
(a browser tab, a video player) to `.m4a` files, without the microphone. You
use it to save shows for language study in English, Russian, Armenian and
Mandarin. Since 2026-12 it also turns recordings into Anki flashcards in the
background.

## How it fits together
```
 Phono.app (SwiftUI, SwiftPM)
   ├─ AppSources            lists running apps (ones playing sound first)
   ├─ SystemAudioRecorder   CATapDescription (one app + its helpers, or all)
   │     └─ private aggregate device ─► IO callback ─► serial queue
   │                                     └─ AVAudioFile AAC 128k ─► ~/Music/Phono/<name>.m4a
   │     watchdog: if Core Audio stalls, rebuild the device, pad the gap with silence
   │     pause: drop buffers and shift the timeline, so a pause leaves no gap
   ├─ AudioCapturePermission  asks via private TCCAccessRequest
   ├─ RecorderPanel / VUMeter / MenuBarGlyph   retro UI, menu-bar timer
   └─ Flashcards/ (after Stop, or "Make Cards" in the ⌘K window; one job at a time)
         AudioPrep   cut silences ≥3 s → 16 kHz WAV (times mapped back to the original)
         Whisper     whisper-cli + ~/Library/Application Support/Phono/Models/ggml-large-v3-q5_0.bin
                     → ~/Music/Phono/Transcripts/<name>.srt
         Anki        AnkiConnect on 127.0.0.1:8765; deck "<show> Vocabulary"; reads known words
         WordPicker  `claude -p` (no tools, no MCP, no settings) + JSON schema → cards with Breakdown
         clips       AVAssetExportSession .m4a per example → storeMediaFile → addNotes
```
- **No database.** Recordings are files in `~/Music/Phono`; job results live in
  `~/Library/Application Support/Phono/flashcards.json`, job work files in `…/Phono/Jobs/<name>/`.
- The app never deletes or edits Anki notes; it only adds (duplicates are skipped per deck).
- It needs **System Audio Recording Only** permission, tied to the app's signature and
  bundle ID (`com.tigrank.phono`; the rename from Earshot means one new prompt).

## Run / deploy
- `./build_app.sh --install` signs with your Apple Development certificate, removes the old
  `/Applications/Earshot.app`, installs `/Applications/Phono.app`. It refuses while a recording runs.
- Needs macOS 26+, Swift 6.2, `brew install whisper-cpp`, Claude Code, Anki + AnkiConnect.
- The `claude` CLI login expires; for background jobs paste a `claude setup-token` token in the
  Flashcards window (stored in the login keychain).
- Don't make test recordings against your real install: they take the name you typed and drop
  files into `~/Music/Phono`. Test the card pipeline with a harness that compiles
  `Sources/Phono/Flashcards/*.swift` plus a `main.swift`, using read-only Anki calls.

## Status (2026-12-13)
- Recorder in real use since 2026-11-17. Renamed to Phono and flashcards added 2026-12-13.
- Pipeline tested stage by stage on 三体 S1E9 (silence cut, Whisper, Anki reads, clip export).
  The Claude step is untested end to end until the CLI is signed in.
- The 三体 deck (60 cards, S1E6–S1E9) was made by hand with the same steps before this existed;
  that working data is in `~/Music/Phono/Flashcards/.work`.

## Next steps
- First real run: 三体 E10 voice memo, once it's exported into `~/Music/Phono`.
- Empty 557-byte recordings happened when Core Audio delivered no buffers at all; Phono now
  deletes such files at Stop and says so. Root cause (probably the source app's audio going
  through a process the tap didn't cover) is not yet known.

## Where things are
`README.md` (features, setup, how it works) · `Sources/Phono/SystemAudioRecorder.swift` (recording) ·
`Sources/Phono/Flashcards/CardMaker.swift` (card pipeline) · `build_app.sh`
