# localdrum

**Practise on your electronic drum kit, see every hit, record it with video on one clock — on your Mac, offline.**

Plug an e-kit into a Mac over USB. localdrum shows each hit as you play: which drum, how hard, and how many
milliseconds early or late against the metronome, or against your own tempo in free play. Record a take, and the
MIDI, the click and the camera are captured on the same clock, so clicking any hit jumps the video to that frame.
Takes hand off to localcut (a companion local video editor) for editing drum videos cut to what you actually
played.

> Status: 0.9.2 — early. macOS 26+ on Apple Silicon. GPL-3.0.

## What it does
- **Live timing** — lanes per drum (crash, ride, hi-hat, toms, snare, kick), each hit coloured green / orange / red
  (in time / close / off), an early–late meter, and three numbers: *In time* (share of hits within the window),
  *Tendency* (average: early or late), *Steadiness* (spread, ± ms).
- **Two ways to practise**
  - *Metronome* — a sample-accurate click (accent on 1, 2/4–7/4, judged on quarters, eighths, triplets, sixteenths
    or sextuplets).
  - *Free play* — no click; your tempo is found from your playing (beat tracking), and timing is judged against
    your own, slowly drifting tempo.
- **Practice tools** — *Speed trainer* (+N BPM every M bars, up to a limit) and *Gap click* (the click goes silent
  for a few bars; you keep time, it keeps measuring).
- **Recording** — one button. Each take is a folder with `take.json` (every hit, click and control change),
  `take.mid` (opens in any DAW) and, if the camera is on, `video.mov` — your Mac's camera or an iPhone via
  Continuity Camera. No audio matching needed: the first video frame is stamped on the same host clock as MIDI.
- **Review** — the whole take on a timeline under the video (click to jump), numbers per drum, early/late and tempo
  bar by bar.
- **Kit** — General MIDI out of the box, your own presets (`~/.config/localdrum/kits/*.json`, matched to a
  module by name), "Learn pads" (hit each pad when asked), a live monitor of what
  the kit sends. Pads your kit has actually sent get a check; the rest are marked as preset guesses, and notes the
  map doesn't know are listed so you can assign them.
- **Latency calibration** — play along with 20 clicks; localdrum sets the click delay so that playing with the
  click scores 0 ms (useful with Bluetooth headphones).
- **Songs** — play a song in Spotify and localdrum shows what's playing, and whether it has a drum chart.
  - **Charts made from the song** — press *Make a Chart*, or just start playing along (it starts by itself).
    localdrum records the song while it plays (skipping around is fine; an unfinished recording is kept and
    continued the next time the song plays). It counts as recorded only when every moment of the song is there,
    start to end, without a gap; a song played to its very end also counts, since the music app's length can run
    a little past its audio. Each moment is placed by the song's own position, so the next song is never
    recorded into it. The chart is then made from the complete recording in one go (about a minute): the drums are separated from the music (Demucs), then the mix and drum stem are analysed separately.
    The automatic draft keeps local variations. Choose **Review with Agent** when it finishes or **More → Transcribe with Agent**
    on a song. The agent checks the pulse, drum sounds and sections and proposes a version to compare.
    The recording is kept in the song's folder (`recording.m4a`, lossless) for re-charting and practice — it stays
    on this Mac (Settings › Charts; check your music service's terms). No way to play the song? *Other Ways ›
    Use an Audio File* or *Use My Playing*.
  - **Charting again** — under *Recordings*: *Make a New Chart* (from the recording in use), *Record Again ›
    Only What's Missing* (silent gaps, e.g. a cut-off end, are recorded when you play them) or *The Whole
    Song*. A new chart is a new version, not used yet.
    *Compare* shows it note by note against the chart in use: green notes are only in it, faint red heads only
    in the other. *Use* switches to it, and every version is kept, so you can switch back and forth any time.
    A new recording is first lined up with the one the beat grid came from (the music app's reported position
    drifts by its output buffering between plays and devices): the hits and the audio are moved by the measured
    lag, so the chart and the music stay together. Old recordings and analyses go to the song's `_legacy/`.
  - **Real drum notation** — the whole song from bar 1 as a complete chart, or as lanes:
    - **Heading:** title, artist, *Transcribed by* (your name, Settings › Charts), tempo (♩ = …), which chart and
      version, and a key to the drums used.
    - **Notation:** standard drum-set notation (VexFlow; hands stems up, feet stems down, × noteheads for
      cymbals, "o" for open hi-hat).
    - **Dynamics:** accents (>) and ghost notes ( ), from each drum's velocities relative to its usual level.
    - **Layout:** one-bar repeats with a count (2, 3, …), empty stretches (intro, breaks, ending) as numbered
      multi-bar rests, and section marks (A, B, …) where the groove changes. Section marks are a guess.

    Click a bar to select it. Bars to review are tinted blue, bars that keep going wrong orange.
  - **The song page** — three tabs.
    - **Chart:** the player, and the chart filling the window (the only thing that scrolls). One row of
      controls: the song's chart or mine, the version (*v2 · Recording 2*: pick another to compare it with
      the one in use, note by note), notation or lanes.
    - **Recordings:** Recording 1, 2, …, which one is in use, and which charts came from each, with *Make a
      New Chart*, *Use This Recording* and *Record Again* (the whole song, or only what's missing).
    - **Takes:** your takes.

    *Review* appears only when there is something to review. The ⋯ menu has export, and getting a chart from
    an audio file or from your playing.
  - **Export a chart** — *Export Chart* (toolbar) › **PDF** (Letter or A4 by your region, paginated, page numbers;
    drawn by the same page as the screen) or **MusicXML** (opens in MuseScore, Dorico, Sibelius, Guitar Pro, with
    each drum's sound, accents, ghost notes, sections and tempo).
  - **The song player** — the song's recording and its chart together, like an editor's transport: play / pause
    (Space), back to the start, ← → by bar, where you are (bar · time); a waveform timeline with bar numbers — click
    or drag to seek. Choose the first and last bar with Loop for seamless repeats; click a bar in the notation to jump there;
    choose a speed preset from 50–100% or open **Set Tempo…** to enter a BPM (25–200% of the song's opening tempo).
    The song header and Mac notation show the adjusted tempo. Pitch stays the same. What you hear is four tracks
    under the timeline, each switched on or off:
    *Music without drums*, *the song's drums* (both separated from the recording), *the chart* (the one shown,
    played by the kit) and *my take* (what you played, in step with the song, played by the kit); a line says what
    you hear, and a levels button balances them. Space plays / pauses, also while the notation has the keyboard. Sound: *This Mac* (default) renders the chart to
    audio and plays it on the same timeline as the recording — locked to the sample, whatever the headphones;
    *Your kit* sends MIDI to the module, early by the Mac's reported output latency; *Follow Spotify* plays the
    chart along with the music app instead. The notation is spaced in proportion to time (equal bars, each
    note at its moment), so the cursor — a soft band of light — moves at an even speed along the line and passes
    exactly over the notes, which light up as they sound (animated at the display's frame rate). While playing, the
    line being played stays in view; when paused, scroll anywhere.
  - **Your take, your version** — press ● in the player to record yourself along with the song (from the playhead;
    the song switches to *without drums* if it has been split). The take is filed under the song and corrected
    before it is compared with the chart: the Mac's output delay taken off, your overall lean removed, hits within
    60 ms of a chart note on the same drum matched to it, the rest snapped to sixteenths or triplets, double
    triggers merged, two hands and two feet — the song page tells you what was corrected. *Listen* plays your
    version (the song's music + your drums) kept in step with the song — your drift through a section taken out,
    your feel inside the bar kept; *Tightened* also nudges each hit halfway to the beat; *Export* saves either as an
    .m4a in the take's folder.
  - **My chart** — your takes build a chart of their own, next to the song's: the first take becomes *My chart
    v1*, later takes propose the bars they play differently (accept / reject, versions, history — the same as the
    song's chart, which your takes never change). Switch between *Song's chart* and *My chart*; in mine, bars that
    differ from the song's chart are purple.
  - **Charts in versions** — both charts change only by *changes to review* (per bar, accept or reject); every
    accept writes a new version, old versions stay and can be brought back. Unsteady bars and rejected changes are
    never proposed; a change in a bar that also keeps going wrong is flagged as a probable habit, and *Accept Safe*
    skips it.
  - **Keeps going wrong** — bars that go wrong in several recent takes (missed notes, extra notes, wrong drum, or
    late/early), with exercises: loop just those bars against the click at 70% / 85% / 100%, full kit, hands only
    or feet only. The notes to play are drawn on the lanes; each pass is scored, and after two clean passes you're
    offered 5% faster.
- **Spaces** — put whatever belongs together in a space: charts, songs, takes, notes (a song and your takes of
  it, grooves you like, a gig's set, a week of rudiments). Add things with **Add to Space** (right-click in the
  library, or ⋯ on a chart). A space can also have a practice plan, if you want one: days made of timed blocks (a chart or some of its bars, a tempo to start at and one to reach),
  the charts it uses, and its review. **Start today** opens a full-window session: each block loops with the click,
  is recorded as a take, and gets faster after a few clean loops in a row (up to its target), then the next block
  starts. A cursor runs over the bars, and you hear the part through your drum sound with the click (*Hear the part*). At the end you add a note and your agent reviews the day and adjusts the next. Each space has its own
  agent conversation. The sidebar: **Spaces**, then the **Library** (charts and songs, takes), the metronome, the
  kit. ⌘N: new space.
- **iPad on the music stand** — *localdrum Stage* shows what the Mac shows, big: the chart with its cursor, the
  practice block under way (tempo, time left, clean loops), and plays, pauses, moves a bar, changes speed, goes to
  the next block. Everything else stays on the Mac (kit, sound, scoring, agent). Turn it on in **Settings › iPad**
  and type the pairing code shown there on the iPad; it finds the Mac on your local network by itself. The chart is
  drawn by the page the Mac sends, so chart drawing on the iPad is always the Mac's. Install: see *iPad* below.
- **Your agent beside you** — the right-hand panel runs your own Claude Code or Codex (the real CLI, in a
  terminal) in the library folder, on every page. It sees what's on screen (song, chart version, selected bar,
  playhead, take) and works through the `localdrum` command and the localdrum skill: fixes a chart ("bar 86 is
  sixteenth hi-hats, not snare"), arranges or writes one (a rock part for a song without drums), finds exercises
  on the web and imports them, judges your takes and coaches you, keeps your **drummer profile** and **practice
  journal** (`~/.config/localdrum/profile.md`, `journal.md`), and hands takes to localcut for videos. Every chart
  change it makes is a new version, not in use: you compare it (added notes green, removed red) and pick.
  **Ask the agent** on a selected bar starts the question for you. ⇧⌘K shows / hides the panel; drag its edge.
- **Complete drum notation** — everything printed drum charts use, in MusicXML's terms, on screen, in the PDF, in
  and out of MusicXML: time signatures and changes (6/8, 7/8 grouped 2+2+3 …), tempo changes, rehearsal marks,
  dynamics, words and hairpins, sticking (R / L), flams, drags and ruffs, rolls (measured and buzz), accents and
  marcato, staccato, tenuto, fermata, ghost notes, open / half-open / closed hi-hat, chokes, cross-stick, China,
  cowbell. Flams, drags and rolls play back as played. Imported repeats, endings and D.C. / D.S. / Coda are written
  out in the order they're played.
- **Charts without a recording** — **+** in the sidebar (or File): *New Chart…* (title, tempo, time, bars) for an
  exercise, a groove or an arrangement; *Import Chart…* for MusicXML (what MuseScore, Dorico, Sibelius, Finale and
  Guitar Pro export) or MIDI files. They play with a click, like a song with its recording; record takes against
  them as usual.
- **Hand-off to localcut** — beats, downbeats and hits on the *video's* clock, in localcut's own beat-file format.

## Install
Needs macOS 26+, Apple Silicon and Xcode (Swift 6).
```bash
git clone <this repository> localdrum && cd localdrum
scripts/build.sh --install      # → ~/Applications/localdrum.app, and the `localdrum` command in ~/.local/bin
```

The Mac build uses ad hoc signing for local use. macOS may ask for permissions again after a rebuild.
To use a specific signing certificate, set `LOCALDRUM_SIGN_IDENTITY`. The build checks that certificate
and its revocation status before replacing an installed copy.
Open localdrum, plug in your kit, press **Space** (metronome) or switch to **Free play** and just play.

Charts from songs need a one-time setup of the chart maker (about 1 GB: Demucs, PyTorch, librosa and ADTOF, in
their own environment under `~/.local/share/localdrum/transcriber`; ADTOF is for non-commercial use): **Settings › Charts › Set Up…**, or
`scripts/install-transcriber.sh`. It needs [uv](https://docs.astral.sh/uv/) (`brew install uv`).

For good drum sound, install a drum instrument plugin (Audio Unit). Free ones work, e.g. Steven Slate Drums Free
or MT Power Drum Kit 2. Pick it in **Settings › Sound › Drum sound** and load a kit in its window
(**Open…**). Step by step, and what to do when a drum stays silent: [docs/drum-sound.md](docs/drum-sound.md).

macOS asks once for each: the camera and microphone (when you turn the camera on), reading what Spotify is playing
(the song and its position), *System Audio Recording* (to record the song for its chart), and notifications (to say
a chart is ready).

## Using it
| | |
|---|---|
| Start / stop the metronome | **Space** or ⌘↩ |
| Record / stop | **⌘R** or the red button |
| Tempo ±1 | ⌘↑ / ⌘↓, or click the number for a slider |
| Kit mapping | sidebar › **Kit** › *Learn Pads* |
| Strictness, latency, sound, camera | **localdrum › Settings…** (⌘,) |
| Show / hide the agent | ⇧⌘K, or ✦ in the toolbar |
| New chart / import a chart | ⇧⌘N / ⇧⌘I, or **+** next to *Songs and charts* |

Judging windows (± ms from the nearest grid slot): Relaxed 20 / 45, Normal 15 / 35, Strict 8 / 20
(green / orange; beyond is red).

## iPad
`scripts/build-ipad.sh` builds *localdrum Stage* (`ipad/`, an XcodeGen project using LocaldrumKit) and installs it on
every paired iPad; `scripts/build.sh --install` runs it too, so the iPad is updated with the Mac app. Once: connect
the iPad over USB and tap **Trust**, turn on **Developer Mode** (Settings › Privacy & Security), and sign in to
Xcode › Settings › Accounts with your Apple ID. With a free Apple ID an install lasts 7 days (it's renewed whenever
the Mac app is installed with the iPad connected or paired). Needs `brew install xcodegen`.

Connection: Bonjour (`_localdrum._tcp`) on the local network and Wi-Fi peer-to-peer only; WebSocket over TLS with a
pre-shared key derived from the 6-digit pairing code (Apple's peer-to-peer pattern). Off until turned on; a new
code in Settings locks out every iPad given the old one.

## Command line
For you, scripts and AI agents. `<take>` is a take folder, its name (or the start of it), or `latest`.
```
localdrum list                          takes, newest first, with a one-line summary
localdrum analyze <take> [--json] [--strict|--relaxed]
                                        timing report: overall, per drum, per bar
localdrum export <take> [--to <dir>]    localcut hand-off files (default: <take>/localcut/)
localdrum path                          where takes, songs, settings and your profile live
localdrum status [--brief]              library, what's on screen in the app, your profile and journal (agents start here)
localdrum songs [--json]                songs and charts
localdrum chart evidence <song> [--separate] --json
localdrum chart show <song> [--bars 12-15] [--version N] [--mine] [--json]
                                        a chart bar by bar, as drummers count (1 e & a); --json: notes to edit
localdrum chart versions <song> [--mine]
localdrum chart propose <song> <notes.json> [--bars a-b | --pickup N] [--mine] -m "what changed"
                                        a new version (not in use) to compare and pick in the app
localdrum chart new --title T --bpm N --bars N [--time 7/8] [--meters "9:4/4"] [--tempos "1:96, 17:120"]
                    [--artist A] [--notes notes.json]
localdrum chart time <song> "1:4/4, 9:7/8"       time signature changes
localdrum chart tempo <song> "1:96, 17.3:120"    tempo changes (charts without a recording)
localdrum chart import <file.musicxml|.xml|.mid> [--title T] [--artist A] [--source URL]
localdrum chart export <song> --musicxml <out> [--version N] [--mine]
localdrum takes [--song <song>] [--json] takes: timing, share of the chart's notes played, hardest bars
localdrum space list | show <space> [--json] | new --title T [--about A] | add|remove <space> <song or take>… | plan <space> <plan.json>
```
`<song>` is a song folder (or the start of it), part of its title, or `current` (on screen in the app).

## Where things are
- Takes: `~/Movies/localdrum/<yyyy-MM-dd-HHmmss>/` (set `LOCALDRUM_TAKES` to change). Under ~/Movies so
  sandboxed editors such as DaVinci Resolve can read the videos.
- Songs: `~/Movies/localdrum/songs/<title>-<id>/` — `song.json` (beat grid), `recording.m4a` (the song, lossless;
  `recording-partial.*` while unfinished), `stem-drums.m4a` / `stem-music.m4a` (the song split into its drums and
  the rest), `audio.json` (hits found in it), `charts/v001.json`… (chart versions),
  `proposals.json` (changes to review).
- Your drummer profile, practice journal and the sources of imported exercises (kept by your agent, yours to
  read and correct): `~/.config/localdrum/profile.md`, `journal.md`, `sources.md`.
- Spaces: `~/Movies/localdrum/spaces/<name>/` — `space.json` (what's in it, plan, sessions), `journal.md` (notes and reviews).
- What's on screen, for the agent: `~/Movies/localdrum/.app/context.json`.
- Settings: `~/.config/localdrum/settings.json` (set `LOCALDRUM_HOME` to change); the drum plugin's settings and
  keys: `~/.config/localdrum/plugins/`.
- File formats: [docs/take-format.md](docs/take-format.md).

## With localcut
`localdrum export <take>` (or **Export for localcut** in a take) writes, on the video's clock:
- `<video>_beats.json` — the same format as localcut's `work/beats/<stem>_beats.json`: copy it there to cut to the
  beat you really played instead of a detected one.
- `<video>_drums.json` — every hit (drum, velocity, ms early/late) and every bar (tempo, in time %), for picking
  the best take or cutting on fills.
- `<video>.mid` — the performance, starting at the video's first frame.

## How it works
- **MIDI** — [SwiftMIDI](https://github.com/orchetect/swift-midi-io) listens to every MIDI source and reconnects
  when the kit is unplugged and plugged in again. Each message keeps the driver's host timestamp.
- **Metronome** — clicks are synthesised in an `AVAudioSourceNode` by counting samples (Apple's HelloMetronome
  pattern), so each beat's output time is known exactly: render host time + frame offset + device latency.
- **Camera** — `AVCaptureSession` → `AVAssetWriter`; the first frame's time is converted from the capture clock to
  the host clock.
- **Free-play tempo** — dynamic-programming beat tracking (Ellis 2007, the method behind librosa's `beat_track`) on
  an onset envelope made from the hits, then a local linear fit, so slow drift is followed but no single hit pulls
  the grid onto itself.
- **Charts from audio** — a Core Audio process tap records the music app (stereo, at the device's real sample rate),
  placed by the song's reported position: while recording, the position is read 10× a second and each block is
  written only once the next reading confirms it; the ≤ 0.1 s around a jump is left out; and a stretch that starts
  inside audio already recorded is lined up with it to the sample by cross-correlation (`SeamAligner`), so seams
  don't click or stutter. The complete recording goes to `transcriber/localdrum_transcribe.py`
  (a resident process):
  - **ADTOF** (Zehren et al. 2023, PyTorch port by X. Riley) scores both the recording and the drum stem.
    The draft combines nearby evidence and checks resonance, sustain and isolated treble attacks.
    ADTOF's model is **CC BY-NC-SA 4.0 — personal, non-commercial use only**; the setup installs it from its own
    repository, localdrum doesn't ship it. Without it (`LOCALDRUM_NO_ADTOF=1`) a built-in finder is used
    (semi-adaptive NMF on the drum stem), which is clearly weaker.
  - `ChartCleanup` (Swift) then writes it down like a drummer would: snapped to the song's beat, one hi-hat state
    per slot, two hands and two feet, no automatic copying across bars. See [the review procedure](skill/transcription.md).
- **Drum sound** — charts and your takes are rendered offline, faster than real time, through a drum instrument
  plugin (Audio Unit) you install, like the produced kits in GarageBand or Logic. **Open…** shows the plugin's own
  window for its kit and mix (kept per plugin in `~/.config/localdrum/plugins/<id>.plist`).
  - **Keys:** drums are sent on the General MIDI map (the rim as the rimshot, 40); a plugin that differs gets a
    keys file (`<id>.keys.json`).
  - **Check:** localdrum plays every drum after loading and lists any that stay silent.
  - **Velocities:** leveled per drum, because e-kit pads read soft (`Dynamics.swift`).
  - **Re-rendering:** done when the plugin, its settings or its keys change.
  - **Without a plugin:** the Mac's basic drums.

  See [docs/drum-sound.md](docs/drum-sound.md) (`PluginDrums.swift`, `PluginKeys.swift`, `ChartRenderer.swift`).
- **Kit sounds** (optional) — macOS's built-in General MIDI drum kit through `AVAudioUnitSampler`.

## Developing
```bash
swift test                          # model, analysis, file formats
scripts/build.sh --open             # build and open the app
swift scripts/fake-kit.swift 120 10 # a virtual "Test Kit" MIDI source playing a groove (bpm, seconds, jitter ms)
LOCALDRUM_TAKES=/tmp/t LOCALDRUM_SELFTEST=10 .build/debug/LocaldrumApp   # record 10 s, print the summary, quit
LOCALDRUM_SHOW=kit|latest|song|exercise .build/debug/LocaldrumApp       # open a page at launch
LOCALDRUM_FIXTURE_DIR=/tmp/demo swift test --filter writeDemoLibraryIfAsked   # a demo song library to look at
# chart maker smoke test (does the pipeline run end to end? — not a quality measure: rendered GM drums aren't music)
swift scripts/render-test-song.swift /tmp/s.wav /tmp/truth.json 120 16
~/.local/share/localdrum/transcriber/bin/python transcriber/localdrum_transcribe.py /tmp/s.wav /tmp/raw.json
.build/debug/localdrum clean-transcription /tmp/raw.json /tmp/clean.json
~/.local/share/localdrum/transcriber/bin/python transcriber/evaluate.py /tmp/truth.json /tmp/clean.json
LOCALDRUM_SELFTEST_CHART=/tmp/s.wav LOCALDRUM_TRANSCRIBER_SCRIPT=$PWD/transcriber/localdrum_transcribe.py .build/debug/LocaldrumApp
```
See [CONTRIBUTING.md](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md) for the rules (the latter also for AI agents working on the code).

## Roadmap
See [TODO.md](TODO.md): Spaces (practice plans, guided sessions, review), editing notes by hand in the notation, a profile and progress page, rim / ride bell / pedal hi-hat, fixing a song's beat by hand, iPad,
progress over weeks, localcut integration on the localcut side (drum sidecar, FCPXML markers).

## Licence
GNU General Public License v3.0 only — see [LICENSE](LICENSE). Third-party code and methods:
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
