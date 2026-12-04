# Contributing to localdrum

Thanks for helping! localdrum is a local-first practice app for electronic drum kits on the Mac. Code, docs, kit
presets, bug reports and (license-clean) test material are all welcome.

## Ways to contribute
- **Report a bug** — open an issue with the *Bug report* template: macOS version, your kit (module family is
  enough), what you did, what happened. **Never attach songs, recordings or takes of your own**; describe them, or
  reproduce with `scripts/fake-kit.swift` / `scripts/render-test-song.swift`.
- **Kit presets** live with each user (`~/.config/localdrum/kits/*.json`), not in the code: the app ships General
  MIDI plus *Learn pads*. Share a preset in an issue or discussion if you like.
- **Pick a task** — see [TODO.md](TODO.md); comment on the issue before larger work so we agree on the approach.
- **Improve docs** — README (people), AGENTS.md (agents working on this repo), docs/take-format.md (file formats).

## Development setup
```bash
git clone <this repository> localdrum && cd localdrum
swift test                         # model, analysis, charts, file formats — all must pass
scripts/build.sh --install         # the app; must build without errors
scripts/install-transcriber.sh     # the chart maker (optional, ~1 GB; needs uv)
```
Requirements: macOS 26+ on Apple Silicon, Xcode (Swift 6). The chart maker: Python 3.12 via `uv`.

Checking without clicking: `LOCALDRUM_SELFTEST=<s>` (record a take and print its summary; pair with
`swift scripts/fake-kit.swift`), `LOCALDRUM_SELFTEST_CHART=<audio>` (chart a file), `LOCALDRUM_SHOW=kit|latest|song`
(open a page), `LOCALDRUM_FIXTURE_DIR=<dir> swift test --filter writeDemoLibraryIfAsked` (a demo song library).
Always with a throwaway `LOCALDRUM_TAKES` / `LOCALDRUM_HOME`, so no personal takes or songs are touched or shown.

## Ground rules (please keep these)
1. **Local-first, privacy-first.** Nothing is uploaded: takes, recordings, songs and charts stay on the Mac. New
   network access (model downloads) must be explicit and documented.
2. **One clock.** Hits, clicks, video and song positions are host time; see AGENTS.md.
3. **The chart is the player's.** Never change a chart without an explicit accept; every change is a new version.
4. **Generic only.** Code, tests, docs and commit messages use neutral examples — never anyone's own songs,
   takes, names, devices (no brands of anyone's kit) or paths.
5. **Licenses.** GPL-3.0-only. Only add code or assets whose license allows it, with their notice in
   THIRD_PARTY_NOTICES.md. Non-commercial models (ADTOF) are installed from upstream, never vendored.
6. **No new heavy dependencies without discussion.** English everywhere.
