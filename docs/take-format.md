# File formats

## Take folder
`~/Movies/localdrum/<yyyy-MM-dd-HHmmss>/`
| File | What |
|---|---|
| `take.json` | the take (below) — the source of truth |
| `take.mid` | Standard MIDI File, format 0, drums on channel 10, one tempo; written from `take.json` |
| `video.mov` | camera recording, if the camera was on |
| `localcut/` | hand-off files, written by `localdrum export` / *Export for localcut* |

## `take.json` — schema `localdrum.take/1`
All times are **seconds since the take started**, on one clock (the Mac's host clock).
```jsonc
{
  "schema": "localdrum.take/1",
  "createdAt": "2026-01-01T12:00:00Z",
  "title": null,                    // optional, set in the app
  "mode": "click",                  // "click" (metronome) | "free"
  "beatsPerBar": 4,
  "subdivision": 4,                 // grid for judging: notes per beat (1, 2, 3, 4, 6)
  "bpm": 90,                        // tempo at the start (metronome mode), else null
  "duration": 61.2,
  "device": "My Drum Module",       // MIDI source name
  "kit": { "name": "General MIDI", "notes": { "36": "kick", "38": "snare" } },
  "inputLatencyMs": 0,              // already subtracted from every hit
  "outputLatencyMs": 12,            // already added to every click (device + user correction)
  "clicks":   [ { "t": 0.62, "beat": 0, "bpm": 90, "audible": true } ],   // as heard; audible=false: gap-click bar
  "hits":     [ { "t": 0.63, "note": 36, "velocity": 101, "piece": "kick" } ],
  "controls": [ { "t": 0.10, "controller": 4, "value": 90 } ],             // e.g. CC4 hi-hat openness
  "video": { "file": "video.mov", "start": 0.41 },                         // or null
  "song": {                                                                 // or null: no song was playing
    "id": "spotify:track:…", "title": "…", "artist": "…", "duration": 215.0,
    "segments": [ { "from": 0.0, "to": 61.2, "offset": 42.7 } ]             // song time = take time + offset
  }
}
```
A new segment starts when the song jumps (seek) or pauses. `offset` already includes the user's *song delay*.
`rate` (optional, default 1): song seconds per take second — below 1 for takes recorded with the song slowed down
(song time = take time · rate + offset). Takes recorded in the song player have their hits already shifted by the
Mac's output latency (the song is heard that much late). In their folder: `my-drums-aligned-v2-<sound>.caf` /
`my-drums-tight-v2-<sound>.caf` (the take rendered, a cache) and `my-version.m4a` / `my-version-tightened.m4a` (exports).
`video.start` is the take time of the video's first frame: **video time = take time − video.start**.

Pieces: `kick snare snareRim hihatClosed hihatOpen hihatPedal tom1 tom2 tom3 tom4 crash crash2 ride rideBell
splash other`.

## `localcut/` hand-off (all times on the video's clock)
Stem = the video's file name without extension (`video`), or `take` when there is no video.

### `<stem>_beats.json` — localcut's beat-file format
```jsonc
{ "file": "video.mov", "duration": 60.8, "tempo_bpm": 90.0, "beat_interval_s": 0.6667,
  "beats": [0.21, 0.88], "downbeats": [0.21, 2.88],
  "onsets_strong": [0.21],          // loud kick / snare / crash hits: good cut points
  "sections": [{ "start": 0, "end": 60.8, "mean_db": 0, "energy": "mid" }], "energy_curve": [],
  "source": "localdrum" }
```
In metronome mode, beat 1 comes from the clicks. In free play it is the beat phase with the most kicks and crashes.

### `<stem>_drums.json` — schema `localdrum.drums/1`
```jsonc
{ "schema": "localdrum.drums/1", "video": "video.mov", "video_start": 0.41, "mode": "click",
  "tempo_bpm": 90.0, "beats_per_bar": 4, "beats": [], "downbeats": [],
  "hits": [ { "t": 0.22, "piece": "kick", "lane": "kick", "note": 36, "velocity": 101,
              "deviation_ms": 3.5, "grade": "inTime" } ],          // grade: inTime | close | off
  "bars": [ { "bar": 0, "start": 0.21, "bpm": 90.0, "hits": 12, "in_time": 0.917, "mean_ms": 2.1, "sd_ms": 6.3 } ],
  "summary": "92% in time · 2 ms late · ±6 ms · 90 BPM" }
```

### `<stem>.mid`
The performance from the video's first frame on, at the take's tempo.

## Songs — `songs/<title>-<id>/`
### `song.json` — schema `localdrum.song/1`
```jsonc
{ "schema": "localdrum.song/1", "id": "spotify:track:…", "title": "…", "artist": "…", "duration": 215.0,
  "createdAt": "…", "beatsPerBar": 4,
  "beats": [-0.21, 0.29],            // song seconds; beat 0 is a downbeat; covers the whole song
  "beatsSource": "take 2026-01-01-120000",
  "currentVersion": 3 }              // chart version in use, or null
```
### `charts/vNNN.json` — schema `localdrum.chart/1` (never rewritten; accepting or reverting writes a new version)
```jsonc
{ "schema": "localdrum.chart/1", "version": 3, "parent": 2, "createdAt": "…", "message": "Accepted bars 9, 10",
  "notes": [ { "pos": 36.5, "piece": "snare", "velocity": 98 } ] }   // pos: beats from beat 0 (1/4 or 1/3 steps)
```
Bar of a note = floor(pos / beatsPerBar); its time = the song grid at `pos`.
### `recording.m4a` — the song (ALAC, lossless, stereo)
Recorded while the song played (or imported from a file), time 0 = song start. While unfinished:
`recording-partial.caf` + `recording-partial.json` (covered ranges, song seconds). Kept unless Settings › Charts ›
*Keep each song's recording* is off. Complete means one covered range from 0 to the end (20 ms seams at most),
or to where the song's audio ended when it played to its end. *Record the Missing Parts* turns a recording back
into a partial one (runs of exact digital silence of 0.5 s or more, or at the very end, count as missing). The
old file moves to `_legacy/recording-<date>.m4a`; a new analysis moves the old `audio.json` to
`_legacy/audio-<date>.json`. Charted again, a song's new recording is lined up with the chart the beat grid came
from (cross-correlation of the hits, ±0.5 s); `recording.m4a` and both stems are then moved by that lag, so song
time stays one timeline.

### `stem-drums.m4a`, `stem-music.m4a` — the recording split by Demucs (ALAC, stereo): the song's drums, and
everything else. Written when the chart is made (or, for older songs, when the song is opened); kept with the
recording.

Charts made from the song's audio carry `"recording": n`, the recording they came from. Recordings are numbered by
when they were recorded: `recording.m4a` (in use) and `_legacy/recording-<date>.m4a` (earlier ones), oldest is 1.
*Use This Recording* swaps the chosen one into `recording.m4a` (the one in use and its stems move to `_legacy/`).

### `chart-vNNN-<notes>-<sound>.caf`, `mychart-…` — a chart version rendered to audio (ALAC); a cache, safe to delete

`<notes>` hashes the chart's notes; `<sound>` is `gm-l` (the Mac's basic kit) or `au-<hash>-l` (the drum plugin and its
settings), so another sound or other plugin settings render anew. The plugin's settings themselves are
`~/.config/localdrum/plugins/<type-subtype-manufacturer>.plist` (the Audio Unit's own state), and
`settings.json` › `drumPlugin` says which plugin (`type`, `subType`, `manufacturer` codes, `name`).
`<id>.keys.json` (optional, user-written): `{"name": …, "keys": {"<drum>": <key 0–127>, …}}` — the plugin's key for
each drum that isn't on its General MIDI key (see docs/drum-sound.md).

### `audio.json` — schema `localdrum.audiochart/1` (hits found in the recording)
```jsonc
{ "schema": "localdrum.audiochart/1", "duration": 215.0,
  "covered": [[0, 61.5], [90.2, 120.0]],      // song seconds analysed so far
  "notes": [ { "t": 12.345, "piece": "snare", "velocity": 101, "confidence": 0.82 } ],
  "method": "htdemucs + semi-adaptive NMF", "updatedAt": "…" }
```
The whole recording is charted at once; the beat grid comes from these hits, and the result becomes chart v1
("Made from the song's audio"). Bars a later analysis adds arrive as proposals whose `takes` is `["song audio"]`.

### Chart maker output — schema `localdrum.transcription/1`
`transcriber/localdrum_transcribe.py` writes `{ "schema", "from", "to", "notes": [ {t, piece, velocity, confidence} ],
"method" }`, times in song seconds (`--offset` + position in the piece), only hits between `from` and `to`.

### `charts-mine/vNNN.json`, `proposals-mine.json` — *my chart*
Same formats as the song's chart and proposals, built from your takes (the song's chart is never changed by
takes). `song.json` › `myVersion` is the version in use.

### `proposals.json`
```jsonc
{ "pending":  [ { "bar": 12, "notes": [ … ], "takes": ["2026-01-01-120000"], "createdAt": "…" } ],
  "rejected": ["12#48:kick,…"],      // proposal ids (bar + note keys) that are never proposed again
  "processedTakes": ["2026-01-01-120000"] }
```

### Notation in charts (0.8; all optional, older files have none)
Each note in `charts/vNNN.json` may carry `sticking` (`R` `L` `B`), `grace` (1 flam, 2 drag, 3 ruff), `tremolo`
(1–3 slashes, 0 buzz) with `length` (quarter notes), `marks` (MusicXML names: `accent` `strong-accent` `staccato`
`tenuto` `fermata` `ghost` `open` `half-muted` `stopped` `choke`). A chart may have `directions`
(`[{pos, kind: dynamics|words|wedge, text}]`) and `sections` (`[{bar (0-based), label}]`; without them the marks
are guessed). New drums: `crossStick`, `china`, `cowbell`.

`song.json` may have `meters` (`[{bar (0-based), beats, beatType}]`; `beatsPerBar` is then the first bar's length
in quarter notes) and `tempos` (`[{pos, bpm}]`, charts without a recording: their beats are made from it). Chart
positions are always quarter notes from beat 0; bars come from `meters`.

### Charts without a recording
A song folder whose `song.json` has an id `local:<uuid>` and `beatsSource` `tempo <bpm>` or `import`: a steady beat
grid from the tempo, no `recording.m4a`. Made by *New Chart…*, *Import Chart…*, `localdrum chart new|import`.
`click-<hash>.caf` is its click track (a cache, safe to delete).

### Proposed versions
`localdrum chart propose` (and the app's agent) writes `charts/vNNN.json` (or `charts-mine/`) with `parent` = the
version in use and `message` = what changed; it is not put in use (`currentVersion` stays) — the player compares
and picks. A song's very first chart is put in use.

## Spaces — `spaces/<name>/` (in the takes root)
### `space.json` — schema `localdrum.space/1`
`title`, `about`, `createdAt`, `materials` (song folder names in it), `takes` (take folder names in it), `days` (a practice plan, optional) — `[{day (1…), title, blocks: [{id, title,
chart (song folder; nil: the click alone), bars ("1-8", as printed), minutes, bpm, targetBpm, step, cleanLoops,
focus}]}]` — and `sessions` — `[{day, startedAt, endedAt, note, blocks: [{block (id), minutes, startBpm, endBpm,
bestCleanBpm, loops, cleanLoops, notesRight (0…1), take (folder name)}]}]`. A clean loop: every note of the bars, on
the right drum, nothing extra. Today is the first day without a finished session; a block starts at the tempo it
was last clean at (between `bpm` and `targetBpm`).
### `journal.md`
Notes and reviews (the player's and the agent's; dated entries). `.codex-session`: Codex has worked here (resume it).

## `.app/context.json` — schema `localdrum.context/1` (in the takes root; what's on screen, for the agent)
`page` (`space` `session` `song` `take` `library` `takes` `practice` `kit`), `space` (folder name), `day`, `block`
(being practised), `song` (folder name), `title`, `artist`, `line` (`song` / `mine`), `version`
(in use), `comparing` (a version shown against it), `selectedBar` and `playheadBar` (1-based, as printed),
`playheadSeconds`, `take` (folder name), `updatedAt`. Rewritten on changes and about once a second while a song
page is open.

## The player's files — `~/.config/localdrum/`
`profile.md` (level, strengths, to work on, goals, kit, taste, how they like to learn — each judgement with its
evidence and date), `journal.md` (dated practice notes), `sources.md` (where imported exercises came from). Plain
Markdown kept by the agent; created from a template when missing, never overwritten by the app.

## Kit presets — `~/.config/localdrum/kits/<name>.json`
```jsonc
{ "name": "My Module", "devices": ["My Module"],          // matched against the MIDI device name
  "notes": { "36": "kick", "38": "snare", "40": "snareRim", "46": "hihatOpen" } }
```

### Exported charts (where you save them)

- **PDF:** Letter or A4 by region, made from the same page that draws the score.
- **MusicXML 4.0** (`.musicxml`, partwise): one percussion part, voice 1 for hands and voice 2 for feet.
  - **Drums:** each drum is an instrument with its General MIDI key (`midi-unpitched` = key + 1).
  - **Marks:** accents are `<accent/>`, ghost notes are `notehead parentheses="yes"`, open hi-hat is
    `<technical><open/>`.
  - **Structure:** sections are `<rehearsal>` and empty stretches are `<multiple-rest>`.
  - **Credits:** title, artist (composer) and transcriber (arranger).

`settings.json` › `yourName` is the name printed as "Transcribed by …" (optional).


## Transcription review

A song chart version may include an integer `pickup` in quarter notes for a short initial bar on an otherwise uniform grid. Absent means no version-specific pickup. On preview or use, the corresponding meter pair groups the same positions and audio times. User-authored meter maps take precedence. An older client ignores this field and displays the song's current meter map.

`localdrum chart evidence` produces a transient JSON report described in [the review procedure](../skill/transcription.md). It never changes a recording or chart. The automatic draft still uses the existing transcription and audio chart schemas.
