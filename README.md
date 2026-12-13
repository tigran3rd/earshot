<p align="center"><img src="Resources/AppIcon-1024.png" width="160" alt="Phono icon"></p>

# Phono

A small retro recorder for macOS that records the audio your apps are playing (a browser tab,
a podcast app, a video player) to `.m4a` files. It never uses the microphone, and you keep
hearing everything normally while it records.

Made for language study: Phono can turn each recording into Anki flashcards, with an audio
clip of the line each word was heard in. (Phono used to be called Earshot.)

## Features

- **Record one app or all apps.** Pick a running app from the Source menu (apps currently
  playing sound are listed first) or choose All Apps. Browser tabs work: Phono taps the app's
  helper processes too, including ones that start playing after you press Record.
- **Named files.** The name field sets the file name, and you can edit it while recording:
  the file takes whatever the field says when you press Stop. Files are saved to
  `~/Music/Phono`, and an existing file is never overwritten (`Name 2.m4a`, `Name 3.m4a`, …).
- **Pause.** The small chrome key next to Record pauses and resumes (⌘P). Paused time leaves
  no gap in the file; the record lamp and the counter blink while paused.
- **Analog VU meter**, a running counter, and a menu bar icon that shows the elapsed time.
- **Real-time files.** If the app goes quiet or its audio process restarts, the gap is kept as
  silence, so timestamps in the file match the original.
- AAC at 128 kbps stereo, about 1 MB per minute.
- **Flashcards** (⌘K): see below.

## Flashcards

After each recording (or when you press **Make Cards** in the Flashcards window), a background
job turns the recording into Anki cards for Mandarin, Russian, Armenian or English:

1. **Cut the silence.** Recordings often run on long after the show stops, and Whisper invents
   text over silence. Silences of 3 s or more are cut, and times are mapped back to the original.
2. **Transcribe** with [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (`whisper-cli`, the
   large-v3 model) and drop the lines Whisper is known to invent. The transcript is saved as
   `~/Music/Phono/Transcripts/<name>.srt`.
3. **Choose words** with the `claude` command-line tool (your Claude subscription): the words most
   worth learning that aren't in the deck yet, each with a reading, a meaning, an example line, a
   translation and a **Breakdown** (what each part means in this word and how they add up).
4. **Cut a clip** of each example line from the recording.
5. **Add the notes to Anki** through the AnkiConnect add-on, opening Anki in the background if
   needed. The deck is named after the show (`三体 S1E9` → `三体 Vocabulary`), and the cards are
   tagged with the episode. Notes are only ever added, never changed or deleted.

The language is guessed from the recording's name (Chinese characters → Mandarin, Cyrillic →
Russian, Armenian letters → Armenian), otherwise Whisper detects it; you can set it per
recording in the Flashcards window.

Setup:

```bash
brew install whisper-cpp
```

- Put a Whisper model (`ggml-large-v3-q5_0.bin` from
  [huggingface.co/ggerganov/whisper.cpp](https://huggingface.co/ggerganov/whisper.cpp)) in
  `~/Library/Application Support/Phono/Models/`.
- Install Claude Code (`claude`). Its normal login expires, so for unattended jobs run
  `claude setup-token` and paste the token under **Claude token…** in the Flashcards window
  (it is kept in your login keychain).
- In Anki, install AnkiConnect (Tools → Add-ons → Get Add-ons, code `2055492159`).

Mandarin cards use any note type that has the fields Hanzi, Pinyin, Meaning, Example,
ExampleEnglish, Audio, Source and Breakdown, or a new **Phono Mandarin** note type. Other
languages use **Phono Vocabulary** (Word, Reading, …).

| Shortcut | Action |
| --- | --- |
| ⌘R | Start / stop recording |
| ⌘P | Pause / resume recording |
| ⌘K | Flashcards window |
| ⌘W | Hide the panel (click the Dock icon to bring it back) |

## Requirements

- macOS 26 or later (uses `CATapDescription.bundleIDs`, new in macOS 26)
- Swift 6.2 toolchain (Xcode 26 or the matching Command Line Tools)

## Build and install

```bash
./build_app.sh --install
```

This builds a release `.app`, signs it with your first *Apple Development* certificate (set
`SIGN_IDENTITY` to choose another), and replaces `/Applications/Phono.app` (and removes an old
`Earshot.app`). Without `--install` it only builds `.build/Phono.app`. It refuses to install
while a recording is in progress.

A stable signing identity matters: macOS ties the audio-recording permission to the app's
signature, so ad-hoc builds lose the permission every time you rebuild.

## Permissions

Phono needs **System Audio Recording Only** (System Settings → Privacy & Security → Screen &
System Audio Recording). It asks on first launch; the gear button shows the current state and
links to the setting.

macOS doesn't reliably show this prompt on its own when a tap starts, so Phono requests it
through the private `TCCAccessRequest` call in TCC.framework (see
`AudioCapturePermission.swift`). That is fine for a personally built app but would not pass
App Store review, and a future macOS release could change it.

## How it works

1. `CATapDescription` describes what to capture: a global stereo tap for All Apps, or the app's
   bundle ID plus its helper bundle IDs with process restore enabled.
2. The tap goes into a private aggregate device, and an IO callback copies each buffer to a
   serial queue that encodes it to AAC with `AVAudioFile`.
3. When a process joins or leaves an app tap, Core Audio can stop calling the IO callback. A
   watchdog notices the stall, rebuilds the aggregate device around the same tap, and pads the
   gap with silence based on host time.

## Project layout

```
Sources/Phono/
  PhonoApp.swift              App entry, menus, menu bar item, the panel's borderless window
  Migration.swift             One-time move of Earshot's folders and settings
  AppModel.swift              Recording flow, file naming, alerts
  SystemAudioRecorder.swift   Core Audio tap → aggregate device → AAC file, watchdog, silence padding
  AppSources.swift            Running apps and the bundle IDs to tap for each
  AudioCapturePermission.swift
  CoreAudioSupport.swift      Small Core Audio property helpers
  RecorderPanel.swift         Panel layout, wood frame, drag handles
  VUMeter.swift
  PanelControls.swift         Source menu, record button, name field, counter, settings, grille
  RetroStyle.swift, MenuBarGlyph.swift
  Flashcards/
    CardMaker.swift           The job queue and pipeline; episode-name parsing
    AudioPrep.swift           Silence cutting, 16 kHz WAV for Whisper, clip export
    Whisper.swift             whisper-cli runner and transcript clean-up
    WordPicker.swift          The prompt and the claude CLI call
    Anki.swift                AnkiConnect client, note types, decks
    FlashcardsView.swift      The Flashcards window
tools/make_icon.swift         Renders Resources/AppIcon.icns (run: swift tools/make_icon.swift)
build_app.sh                  Builds, signs and optionally installs the .app
```
