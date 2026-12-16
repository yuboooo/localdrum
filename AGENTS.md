# AGENTS.md — for AI agents working on this repository

## What is here
- `Sources/LocaldrumKit/` — model (`Take`, `Hit`, `KitMap`), analysis (`Grid`, `BeatTracker`, `Analyzer`), file
  formats (`Export.swift`: MIDI file, localcut hand-off), storage (`Store.swift`: paths, take folders),
  `Settings`; songs (`Song.swift`: `SongRef` take→song time, `Song` grid), charts (`Chart.swift`: versions,
  `Quantizer`, `ChartCompare`/`NoteMatch`, `Proposals`, `Coach` trouble spots, `Exercise`), `SongLibrary.swift`
  (song folders: ingest a take, accept / reject / revert), `AudioChart.swift` (hits heard in the song, coverage,
  `ChartCleanup`, draft → v1), `SeamAligner.swift` (sample-accurate seams in recordings), `TakeCorrection.swift`
  (a take as meant: latency + lean removed, matched to the chart, snapped, cleaned; tightened versions),
  `Recordings.swift` (a song's numbered recordings),
  `Score.swift` (chart heading, accents / ghost notes, section marks), `MusicXML.swift` (MusicXML 4.0 export),
  `ChartEditing.swift` (every change a new version not in use; charts without a recording; tempo and time
  signature maps), `ChartImport.swift` (MusicXML / MIDI in, repeats and jumps played out), `Meter.swift` (time
  signatures, `BarMap` — always find bars through it, never `pos / beatsPerBar`; tempo changes, directions,
  rehearsal marks), `Performance.swift` (flams, drags, rolls as the strokes that play), `Stage.swift` + `StageTLS.swift` (the iPad stage: messages, connection), `Space.swift` (spaces: what's in them, plan of
  days and blocks, sessions; `SpaceLibrary`), `AgentContext.swift` (what's on screen → `.app/context.json`; the player's profile,
  journal, sources).
  No UI, no audio: everything here is unit-tested.
- `Sources/localdrum-cli/` — the `localdrum` command (`list`, `analyze`, `export`, `path`, `status`, `songs`,
  `chart …`, `takes`, `space …`; `Library.swift`, `Spaces.swift`): what the agent works through.
- `skill/` — the agent skill (`SKILL.md`), linked into `~/.claude/skills` and `~/.codex/skills` by
  `scripts/build.sh --install`. Using localdrum as the player's agent is that file's job; this one is for
  changing the code.
- `Sources/Localdrum/` — the Mac app (target `LocaldrumApp`; SwiftUI, macOS 26): `AppModel` (state, recording,
  calibration, exercises), `AudioEngine` (metronome + kit sounds), `MIDIInput` (SwiftMIDI), `Camera` (capture →
  AVAssetWriter), `NowPlaying` (Spotify's scripting interface: track + position only), `AppAudioTap` (Core Audio
  process tap of the music app), `ChartMaker` (pieces of the song → chart maker process → `SongLibrary.addAudio`),
  `PluginDrums` (the user's drum instrument plugin, rendered offline; key maps in `PluginKeys`, velocities in `Dynamics`), `ChartPlayer` (chart playback; with the recording the drums are pre-rendered by `ChartRenderer` and played on the
  same audio timeline — never schedule them with timers against a recording), MIDI out to the kit,
  `AgentPanel` (the player's Claude Code / Codex in a SwiftTerm terminal, as in localcut), `AgentLink` (context
  out, library changes in), `ClickTrack` (the click as a track for charts without a recording), `NewChartView`, `SpaceViews` (space page,
  guided session, library and takes lists), `StageServer` (the iPad stage: listener, pairing code in the Keychain, what pages publish), `SessionRunner` (a day played block by block: exercise loop, take,
  tempo steps on clean loops),
  `Transport` (song player UI: waveform seeking, loop by bar number, percentage and BPM speed controls, mix), `NotationView` (WKWebView + `Resources/notation/notation.html`, VexFlow; the same page lays out PDF pages for `ScoreExport`), views (`PracticeView`,
  `TakeView`, `SongView`, `KitView`, `SettingsView`).
- `transcriber/` — the chart maker (Python, own environment; `scripts/install-transcriber.sh`): Demucs separation +
  ADTOF hits (or the built-in NMF finder) in `localdrum_transcribe.py` (`--serve` for the app), `evidence.py` (mix and stem analysis for the draft and CLI), `skill/transcription.md` (agent review), `evaluate.py`
  (F1 against a truth file — smoke tests only), `tune.py` (dev tool for the built-in finder). `scripts/render-test-song.swift` renders test songs with known drums.
- `ipad/` — *localdrum Stage*, the iPad app (XcodeGen `project.yml`; `StageClient`: Bonjour browse, TLS-PSK
  connection, messages; `StageViews`: pairing, the chart page, controls). Shares `Stage.swift` / `StageTLS.swift`
  (messages, connection parameters) with the Mac's `StageServer`. `scripts/build-ipad.sh` builds and installs.
  Never widen the listener beyond the local network or drop the TLS-PSK.
- `Tests/LocaldrumKitTests/` — Swift Testing. `scripts/build.sh` — app bundle. `scripts/fake-kit.swift` — virtual kit.
- `docs/take-format.md` — every file format. `docs/drum-sound.md` — the drum plugin SOP (players and agents).

## Rules
- **One clock.** Hits (MIDI host timestamps), clicks (render host time + device latency) and video (first frame,
  capture clock → host clock) are all mach host time. Never timestamp with `Date()` or "when the main thread saw
  it" — that adds 0–20 ms of jitter and breaks scoring.
- **No Objective-C exceptions.** AVFoundation reports misuse (playing an unconnected player node, connecting with
  a bad format, …) by raising, which Swift can't recover from — the app then fails in odd places later. Only call
  `play()` on nodes you connected and scheduled; check formats before connecting.
- **Timers on the main actor** hop with `Task { @MainActor in … }`, not `MainActor.assumeIsolated`.
- **Real-time code stays real-time.** The `AVAudioSourceNode` render block only touches its `Mutex` state: no
  allocation-heavy work, no locks shared with the UI beyond that, no logging.
- **Formats are versioned.** `take.json` (`localdrum.take/1`) and `*_drums.json` (`localdrum.drums/1`) are read by
  other tools (localcut). Add fields only with defaults; change meaning only with a new schema version;
  `<stem>_beats.json` must stay compatible with localcut's beat files.
- **Two charts, both the player's.** The song's chart (from its audio) and *my chart* (from takes). Takes only
  ever go to my chart; never change either without an explicit accept; every change is a new version.
- **Songs, not services.** Describe song features generically ("the song that's playing", "your music app").
  Song recordings are the user's, on their Mac only (song folder, kept by default, Settings › Charts): never
  upload them, never put them (or any song-derived file) in the repository, tests or docs.
- **Charts come from the whole recording**, not from pieces as it plays (the user's decision: consistency across the
  song beats early drafts).
- **Pick transcription models by published results on real music** (MDB-Drums, ENST, RBMA, ADTOF sets), not by
  our own renders. `scripts/render-test-song.swift` + `transcriber/evaluate.py` are smoke tests (the pipeline runs,
  times line up, classes aren't swapped) — never tune thresholds on them or quote them as accuracy.
- **Licences of models.** ADTOF is non-commercial: install it from upstream in the user's environment, never
  vendor its code or weights, keep the built-in finder working without it.
- **Animate where you draw.** Playback cursors run on the page's / view's own frame clock from an anchor (position,
  speed, loop); Swift only sends anchors on changes and ~1×/s. Never push positions at a high rate across bridges.
- **Simple UI.** Few controls on screen, plain words ("In time", "Tendency", "Steadiness"), system components and
  Liquid Glass for floating controls only (not on content). Every number on screen must be explainable in a sentence.
- **Docs ship with the change** — README (features, shortcuts, CLI), docs/take-format.md (any file change),
  TODO.md, CLI help (`main.swift` header + usage), this file, version (`scripts/build.sh` VERSION).
- **English** everywhere (code, UI, docs, commits, file names).
- **Generic only.** Nothing from anyone's own kit, takes, songs, videos, names or paths — in code, tests, docs,
  examples or commits. No device brands in code: kit presets other than General MIDI are user files
  (`~/.config/localdrum/kits/*.json`).
- **Drum sound comes from the user's plugin.** Don't bundle or download sample libraries; host the Audio Unit the
  user chose (`PluginDrums`), the Mac's GM kit as the fallback.
- **The agent works through the CLI.** No MCP server, no second implementation: anything the agent should be able
  to do is a `localdrum` command (with `--json` where it reads data) and a row in `skill/SKILL.md`. Agents change
  charts only as proposals (new versions not in use). Claude Code and Codex are both supported — don't hard-code one.
- **No home-made formats or methods where a standard exists.** Charts in and out: MusicXML, MIDI; notation as
  printed charts are set; scoring and practice advice from published practice (cite it in the skill).
- **License: GPL-3.0-only.** Code you copy must be GPLv3-compatible, with its notice added to
  THIRD_PARTY_NOTICES.md. Non-commercial or unlicensed code (e.g. ADTOF models, repos without a licence) may be
  read for ideas only.

## Before you finish
- Commit completed source changes locally in Git. Keep only one installed Mac app at
  `~/Applications/localdrum.app` and remove temporary app copies after a successful update.
  Use Git history for previous versions.
- Use the Mac build script's default local signing. Set `LOCALDRUM_SIGN_IDENTITY` only for an explicitly
  chosen certificate. After installing, verify a fresh launch from the installed bundle and confirm it is still
  present before reporting success. If macOS refuses to launch it or the bundle disappears, assess the signed
  build with `spctl --assess --type execute --verbose=4` and inspect the launch log for `dev.localdrum.app`.
  A revoked certificate can pass `codesign --verify` and appear valid in the keychain. Rebuild from source with
  default local signing if the certificate is revoked.

```bash
swift test
scripts/build.sh                                   # if Sources/Localdrum changed
T=$(mktemp -d); swift scripts/fake-kit.swift 120 10 & LOCALDRUM_TAKES=$T LOCALDRUM_SELFTEST=10 .build/debug/LocaldrumApp
#   → "SELFTEST … 100% in time · centred · ±0 ms · 120 BPM" (free play; set "mode" in a LOCALDRUM_HOME settings.json)
```
`LOCALDRUM_AUTOPLAY=<s>` (+ `LOCALDRUM_AUTORECORD=1`) plays (and records) muted for 8 s on the page given by
`LOCALDRUM_SHOW=song:<folder>`; an auto-recorded take is never saved. Never let a test write into the user's
library.
`LOCALDRUM_SELFTEST_PLUGIN=<name>` (with a temporary `LOCALDRUM_HOME`) loads that drum plugin, reports what it
looks like, renders every drum once to `/tmp/ld-plugin.caf` and quits (`…_WINDOW=1` also opens its window,
`…_SCAN=1` plays every key) — see docs/drum-sound.md › For agents.
`LOCALDRUM_SHOW=space:<folder>` opens a space (`LOCALDRUM_SESSION=1`: its session's first screen; don't start it
in tests — it clicks and records); `LOCALDRUM_SHOW=library` the library.
`LOCALDRUM_COMPARE=<version>` and `LOCALDRUM_TAB=chart|recordings|takes|review` (with `LOCALDRUM_SHOW=song:<folder>`)
open the song comparing that version, or on that tab.
`LOCALDRUM_SELFTEST_EXPORT=<song folder>[:mine]` writes that chart to `/tmp/ld-chart.pdf` and `.musicxml` (read-only
on the library) — look at the pages.
For UI changes, look at it: `LOCALDRUM_SHOW=kit|latest|song|exercise` opens a page at launch;
`LOCALDRUM_FIXTURE_DIR=<dir> swift test --filter writeDemoLibraryIfAsked` writes a demo song library to open.
