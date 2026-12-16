#!/bin/zsh
# Build the localdrum Mac app → build/localdrum.app (with the `localdrum` command line inside)
#   scripts/build.sh              build
#   scripts/build.sh --install    build, move to ~/Applications/localdrum.app, link the CLI to ~/.local/bin/localdrum
#   scripts/build.sh --open       build and open
set -e
cd "$(dirname "$0")/.."
VERSION=0.9.2
swift build -c release
APP=build/localdrum.app
mkdir -p build && touch build/.metadata_never_index      # keep the build copy out of Spotlight / Launchpad
if [[ ! -f Resources/AppIcon.icns ]]; then
  swift Resources/make-icon.swift build/icon-1024.png
  rm -rf build/AppIcon.iconset && mkdir build/AppIcon.iconset
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon-1024.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon-1024.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
  done
  iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
fi
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/LocaldrumApp "$APP/Contents/MacOS/localdrum-app"
cp .build/release/localdrum "$APP/Contents/MacOS/localdrum"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
mkdir -p "$APP/Contents/Resources/transcriber"                                  # the chart maker (Python), set up on demand
cp transcriber/decoder.py transcriber/evidence.py transcriber/localdrum_transcribe.py transcriber/requirements.txt "$APP/Contents/Resources/transcriber/"
cp scripts/install-transcriber.sh "$APP/Contents/Resources/transcriber/install.sh"
cp -R Resources/notation "$APP/Contents/Resources/notation"                     # drum notation (VexFlow, MIT)
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md"
{
  echo '<html><body style="font: 11px -apple-system; white-space: pre-wrap">'
  echo 'localdrum — GNU General Public License v3.0 only.'
  echo 'The full licence and the third-party notices are inside the app (Contents/Resources) and in the repository.'
  echo ''
  sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' THIRD_PARTY_NOTICES.md
  echo '</body></html>'
} > "$APP/Contents/Resources/Credits.html"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>localdrum</string>
  <key>CFBundleDisplayName</key><string>localdrum</string>
  <key>CFBundleIdentifier</key><string>dev.localdrum.app</string>
  <key>NSLocalNetworkUsageDescription</key><string>localdrum shows your chart on your iPad on the music stand (Settings › iPad).</string>
  <key>NSBonjourServices</key><array><string>_localdrum._tcp</string></array>
  <key>CFBundleExecutable</key><string>localdrum-app</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSCameraUsageDescription</key><string>localdrum records video of your playing, in sync with every hit.</string>
  <key>NSAppleEventsUsageDescription</key><string>localdrum reads which song your music app is playing, and where in the song it is, so your takes line up with the song.</string>
  <key>NSAudioCaptureUsageDescription</key><string>localdrum listens to the song your music app is playing to write its drum chart. The sound is analysed piece by piece and not kept.</string>
  <key>NSMicrophoneUsageDescription</key><string>localdrum records sound with the video of your playing.</string>
</dict></plist>
PLIST
# Sign for local use by default. A certificate must be selected explicitly because a revoked
# Apple Development identity can still appear in the local keychain's list of valid identities.
IDENTITY="${LOCALDRUM_SIGN_IDENTITY:--}"
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
if [[ "$IDENTITY" != "-" ]]; then
  (
    cert_dir=$(mktemp -d "${TMPDIR:-/tmp}/localdrum-signing.XXXXXXXX")
    trap 'rm -rf -- "$cert_dir"' EXIT
    codesign --display --extract-certificates="$cert_dir/cert" "$APP"
    cert_args=()
    for cert_file in "$cert_dir"/cert*(N); do
      cert_args+=(-c "$cert_file")
    done
    if (( ${#cert_args} == 0 )) || ! security verify-cert -p codeSign -R ocsp -R require "${cert_args[@]}"; then
      echo "Could not verify the selected signing certificate. Use a valid identity or omit LOCALDRUM_SIGN_IDENTITY for a local build." >&2
      exit 1
    fi
  )
fi
echo "built $PWD/$APP"
if [[ "$1" == "--install" ]]; then
  mkdir -p ~/Applications
  # Swap on the same volume. A failed rename leaves the installed version untouched.
  swift - "$APP" "$HOME/Applications/localdrum.app" <<'SWIFT'
import Darwin
let source = CommandLine.arguments[1], destination = CommandLine.arguments[2]
if renamex_np(source, destination, UInt32(RENAME_EXCL)) != 0 {
    guard errno == EEXIST, renamex_np(source, destination, UInt32(RENAME_SWAP)) == 0 else {
        perror("install localdrum")
        exit(1)
    }
}
SWIFT
  rm -rf "$APP"
  mkdir -p ~/.local/bin && ln -sf ~/Applications/localdrum.app/Contents/MacOS/localdrum ~/.local/bin/localdrum
  echo "installed ~/Applications/localdrum.app and ~/.local/bin/localdrum"
  # the agent skill, for Claude Code and Codex (whichever is installed): a link to this repository's skill/
  REPO="$PWD"
  for ag in claude codex; do
    command -v "$ag" >/dev/null || continue
    if [[ $ag == claude ]]; then dir="$HOME/.claude/skills"; else dir="${CODEX_HOME:-$HOME/.codex}/skills"; fi
    dst="$dir/localdrum"
    if [[ -e "$dst" || -L "$dst" ]] && [[ "$(readlink "$dst")" != "$REPO/skill" ]]; then
      echo "!! $dst exists and isn't this repository's skill — left as it is"; continue
    fi
    mkdir -p "$dir" && ln -sfn "$REPO/skill" "$dst" && echo "skill: $dst → $REPO/skill"
  done
  # the iPad stage app, when an iPad is paired (renews a free account's 7-day install with every update)
  [[ -n "$LOCALDRUM_NO_IPAD" ]] || scripts/build-ipad.sh || echo "iPad: not updated (see above)"
fi
if [[ "$1" == "--open" ]]; then open "$APP"; fi
