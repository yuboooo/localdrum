# Drum sound — SOP

localdrum doesn't make drum sounds itself. Charts and your takes are played by a **drum instrument plugin**
(an Audio Unit, the same kind GarageBand and Logic load) that you install. The plugin is rendered offline, faster
than real time, into a file that plays sample-locked with the song. Without a plugin you hear the Mac's basic
General MIDI drums, which are fine for checking notes but not for listening.

What you play on the e-kit is only *which drum, when, how hard* (MIDI). The sound you hear is always rendered,
so the plugin decides how good it is.

## For players

### 1. Install a drum plugin
Any drum instrument with an **AU** version for Apple silicon works. Some that do:

| Plugin | Price | Notes |
|---|---|---|
| Steven Slate Drums 5.5 Free | free (account) | A produced rock kit, mixed and ready. Installed with its *Audio Center* app. |
| MT Power Drum Kit 2 | free | Simple, no account. Its hi-hat pedal is key 65 (see step 4). |
| EZdrummer 3 | paid, one-time | The easiest "sounds like a record" kits. |
| Superior Drummer 3 | paid, one-time | The studio standard: the most realistic and the most to adjust. |

With an installer that asks where to put the sample library, choose a folder on your Mac's own disk (for example
*Music*). iCloud Drive, Dropbox and external disks that you unplug don't work. If it asks about formats, keep
**AU**.

### 2. Choose it in localdrum
**Settings › Sound › Drum sound** → pick the plugin. localdrum loads it, then plays every drum once to check.

### 3. Choose a kit in the plugin
Many sampled plugins start with **no kit loaded**. Settings then says *"loaded but has no kit yet"*.
1. Click **Open…**. The plugin's own window opens.
2. Load a kit preset in it (often in a *Kit* or *Preset* browser).
3. Close the window. localdrum checks again and remembers the plugin's settings (kit, mix) for next time.

The first check can take up to a minute: big kits load gigabytes of samples, cymbals usually last.

### 4. If a drum makes no sound
Settings lists the drums that stayed silent, e.g. *"No sound from: Ride, Crash"*. Either the kit has no such
drum, or the plugin puts it on another key than General MIDI. Most plugins show their key map (a *Map* tab). Write
the keys that differ into `~/.config/localdrum/plugins/<plugin id>.keys.json`, next to the `<plugin id>.plist`
that is already there:

```json
{
  "name": "My drum plugin",
  "keys": { "hihatClosed": 66, "hihatOpen": 70, "hihatPedal": 72, "crash": 55, "tom2": 47 }
}
```

Drum names: `kick snare snareRim hihatClosed hihatOpen hihatPedal tom1 tom2 tom3 tom4 crash crash2 splash ride
rideBell` (`tom1` is the highest tom). Drums you leave out keep their General MIDI key. Pick the plugin again in
Settings (or restart localdrum) to apply. Renders are redone by themselves: their file names include the
plugin, its settings and the keys.

### 5. Listen
In a song, switch between **Song's chart**, **My chart** and **My take**. All three go through the same plugin.
Your takes' velocities are leveled per drum before rendering: e-kit pads report softer hits than a drummer plays,
so your strong hits become full hits, and accents and ghost notes stay as they were.

## For agents

The code: `Sources/Localdrum/PluginDrums.swift` (load, check, render, window, state),
`Sources/LocaldrumKit/PluginKeys.swift` (key maps), `Sources/LocaldrumKit/Dynamics.swift` (velocity leveling),
`Sources/Localdrum/ChartRenderer.swift` (cache names, GM fallback). Rules:

- **Never bundle or download sample libraries.** Host the plugin the user installed. The GM kit is the fallback.
- **Never touch the user's settings in tests.** Use a temporary `LOCALDRUM_HOME`. To test with the user's plugin
  setup, *copy* `~/.config/localdrum/plugins` into it.
- **Don't drive the plugin's UI.** Choosing a kit is the user's step (3 above). Accounts, payments and
  installers are theirs too.
- Key maps for particular plugins are user files, not code (like kit presets).

### Check a plugin
```bash
H=$(mktemp -d); T=$(mktemp -d); cp -R ~/.config/localdrum/plugins "$H"/ 2>/dev/null
LOCALDRUM_HOME=$H LOCALDRUM_TAKES=$T LOCALDRUM_SELFTEST_PLUGIN=<part of its name> .build/debug/LocaldrumApp
cat /tmp/ld-plugin.txt      # status, silent drums, key per drum; /tmp/ld-plugin.caf has every drum, 1 s apart
```
- `auval -s aumu` lists the instrument plugins. `lipo -archs <component>/Contents/MacOS/*` should include
  `arm64`.
- `silent` with no drums sounding means no kit is loaded: ask the user to do step 3.
- To find a plugin's keys, add `LOCALDRUM_SELFTEST_PLUGIN_SCAN=1`. It plays every key 0–127, 0.6 s apart, into
  `/tmp/ld-plugin-scan.caf`. Short and bright means hi-hat, long and bright means cymbals; toms fall in pitch.
  Better still, the plugin's state (`<id>.plist`) often names its articulations with their keys.
- Sanity-check a render per drum: kick lowest, toms falling in pitch, closed hat short and open hat long,
  cymbals long and bright. Then hand the user what to listen for. Your measurements aren't a verdict on sound.

### Known behaviour
- Sampled plugins load samples in the background after opening, even when rendering offline. That's why
  `waitForSound` checks every drum, not just the first one.
- Plugins can't be shared across engines. `PluginDrums` keeps one instance in its own offline engine.
- The plugin's window edits that same instance. Closing it saves `fullState`, changes the render tag and checks
  again.
