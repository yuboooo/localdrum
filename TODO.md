# TODO

## Transcription (0.9)
- Compare reviewed drafts on more licensed, annotated recordings, including shuffled and changing meters.
- Track changes in per-class precision and recall separately from beat and downbeat accuracy.

## Done (0.1)
- Live lanes, early/late meter, In time / Tendency / Steadiness; Metronome and Free play (beat tracking)
- Sample-accurate metronome on the MIDI clock; speed trainer; gap click
- Recording: take.json + take.mid + camera video on one clock; review with click-to-seek timeline, per-drum and
  per-bar numbers
- Kit presets, Learn pads, live monitor, confirmed vs preset pads, unknown notes; latency calibration
- `localdrum` CLI (list / analyze / export); localcut hand-off files
- Songs: what Spotify plays; takes on song time; chart versions from your takes with per-bar accept / reject,
  revert; trouble spots; looped exercises (speed, hands / feet), scored per pass
- Song playback speed presets and direct BPM entry, with adjusted tempo in the Mac song header and notation
- Recordings complete only without gaps; record missing parts; chart again as a new version (look, compare, use)
- Complete charts: heading, key, dynamics (accents, ghost notes), repeat counts, multi-bar rests, section marks;
  PDF (paginated) and MusicXML export
- Drum sound from the user's instrument plugin (Audio Unit), rendered offline; its window and settings kept;
  per-plugin key maps (user files); every drum checked after loading; e-kit velocities leveled
- Takes recorded in the song player, corrected (latency, lean, chart snap, cleanup); listen to / export your version
  (as played or tightened)
- Drum notation (VexFlow) and chart playback through the kit (MIDI out) or the Mac, alone or with the song
- Charts from a recording of the whole song (process tap → recording.m4a → Demucs + ADTOF → clean-up), resumable
  recording, notification; from an audio file; or from your own take

## Done (0.8)
- Agent panel: the player's Claude Code or Codex beside every page, seeing what's on screen; the localdrum skill
- CLI for the agent: `status`, `songs`, `chart show|versions|propose|new|import|export`, `takes`
- Every chart change a proposal (new version not in use); charts without a recording (written, imported); click track
- Import MusicXML and MIDI; drummer profile, practice journal, sources (Markdown, kept by the agent)
- Charts written per beat as sixteenths or triplets (no mixed beats); notation fixed after triplets
- iPad stage app: the Mac's screen on the music stand (chart + cursor, practice block, controls), local network, pairing code
- Sessions: a cursor runs over the block's bars; the part is heard through the drum sound, sample-locked to the click ("Hear the part")
- Spaces: charts, songs, takes and notes that belong together (Add to Space); optionally a plan of days and timed blocks (written by the agent), guided sessions (loop at the last clean
  tempo, recorded, faster after clean loops), note + the agent's review and next-day changes, one conversation each;
  sidebar as Spaces / Library / Metronome / Kit
- Complete drum notation (MusicXML): meters and changes, tempo changes, rehearsal marks, dynamics / words /
  hairpins, sticking, flams / drags / ruffs, rolls, articulations, hi-hat open / half / closed, chokes; cross-stick,
  China, cowbell; repeats and jumps played out on import; flams and rolls played back

## Done (0.9.1)
- Enter the start and end bar to loop; drag the waveform to seek.

## Next
- [ ] Session: wait mode (the loop waits for the right note)
- [ ] Repeats kept as signs on the page (now written out); grace-note room in time-proportional spacing
- [ ] Exercises (loop a bar) in odd meters: loops of non-whole quarter-note length
- [ ] A profile and progress page in the app (profile.md, journal, best clean tempo per exercise)
- [ ] Speed trainer for charts (start slower, +N % after M clean loops, as Soundslice / Melodics)
- [ ] Beat grid for songs without drums (arranging): tempo from the music, or tapped
- [ ] Chart vs the song's drum stem bar by bar (where a transcription is probably wrong), for the agent
- [ ] Try with real players: tune judging windows, the free-play tracker on fills and rubato, double triggers
- [ ] Hi-hat openness from CC4 (open/closed by pedal position, not only by note)
- [ ] Grooves and exercises: a small built-in library (own content / CC-BY Groove MIDI Dataset patterns), judged
      note-by-note (missed / extra / wrong drum), with drum notation (VexFlow, MIT, in a web view)
- [ ] Import rhythm-game drum charts (`.mid` PART DRUMS / `.chart`, CC0 spec)
- [ ] Chart maker: try on real songs; rim / ride bell / pedal hi-hat (ADTOF can't tell them: relabel with a
      second model such as ADT_STR, CC BY-SA, on the drum stem); YourMT3+ as an alternative engine
- [ ] Fix the downbeat / tempo of a song by hand; songs with tempo changes
- [ ] Edit a chart note by note (in the notation)
- [ ] Count-in before recording; camera with song-player takes
- [ ] Choose any installed Audio Unit drum instrument (AU hosting); the sampled kit for live playing too
- [ ] A chart branch "my version" built from your takes (separate from the song's chart)
- [ ] Re-chart a song from its recording (when the chart maker improves)
- [ ] Songs from other sources: audio files, ShazamKit for any app
- [ ] Advice in words after a take (on-device Apple Intelligence), from the per-bar comparison
- [ ] Edit a chart bar by playing it once ("overwrite bar with what I play next")
- [ ] "Play it for me": hear an exercise through the kit sounds before playing it
- [ ] Wait mode, loop a section, count-in options
- [ ] Progress over weeks: in time % and steadiness per drum and per tempo; best clean BPM per exercise
- [ ] Render the take with kit sounds to audio (offline AVAudioEngine) — clean drum audio for videos
- [ ] localcut side: read `<stem>_drums.json` (sidecar in `work/drums/`), FCPXML markers for bars / misses,
      "cut lands on a hit" check, best-take picking
- [ ] Live kit sounds on the Mac through the drum plugin (now: the basic GM kit)
- [ ] iPad on its own (the kit over USB to the iPad, a copy of charts and spaces)
- [ ] Stage: clock sync between Mac and iPad (now the cursor trails by the network delay, a few ms on Wi-Fi)
