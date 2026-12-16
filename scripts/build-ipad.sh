#!/bin/zsh
# localdrum Stage — the iPad app (the Mac's screen on the music stand). Builds it and installs it on every iPad
# that's connected (USB) or paired over Wi-Fi.
#   scripts/build-ipad.sh            build + install
#   scripts/build-ipad.sh --check    say whether an iPad is ready, install nothing
# Signing: your Apple ID's team in Xcode (Settings › Accounts). With a free (Personal Team) account an install is
# good for 7 days; scripts/build.sh --install runs this too, so it's renewed whenever the Mac app is updated.
# The iPad has to trust this Mac (tap Trust when connected) and have Developer Mode on (Settings › Privacy &
# Security › Developer Mode).
set -e
cd "$(dirname "$0")/.."
command -v xcodegen >/dev/null || { echo "xcodegen is needed: brew install xcodegen"; exit 1; }
# paired iPads that are reachable now (USB or Wi-Fi), from devicectl's JSON
J=$(mktemp); xcrun devicectl list devices --json-output "$J" >/dev/null 2>&1 || true
ipads=(${(f)"$(/usr/bin/python3 -c '
import json, sys
try: d = json.load(open(sys.argv[1]))
except Exception: sys.exit(0)
for x in d.get("result", {}).get("devices", []):
    hw, cp = x.get("hardwareProperties", {}), x.get("connectionProperties", {})
    if hw.get("deviceType") == "iPad" and hw.get("reality") == "physical" and cp.get("pairingState") == "paired" \
       and cp.get("tunnelState") != "unavailable":
        print(x.get("identifier") + " " + hw.get("udid", ""))
' "$J")"})
rm -f "$J"
if [[ "$1" == "--check" ]]; then
  if (( ${#ipads} )); then echo "ready: ${#ipads} iPad(s)"; else echo "no paired iPad (connect it, unlock it, tap Trust)"; fi
  exit 0
fi
if (( ! ${#ipads} )); then
  echo "iPad: none paired and available — connect it over USB, unlock it, tap Trust (then run scripts/build-ipad.sh)"
  exit 0
fi
# the team of this Mac's Apple Development certificate (the Apple ID signed in to Xcode)
TEAM="${LOCALDRUM_TEAM:-$(security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]*\).*/\1/p' | head -1)}"
[[ -n "$TEAM" ]] || { echo "no Apple Development certificate: sign in to Xcode › Settings › Accounts with your Apple ID"; exit 1; }
(cd ipad && xcodegen generate --quiet)
DD=build/ipad-dd
# built for each iPad by its hardware id: that registers it with the team, so the profile covers it
dests=(); for entry in $ipads; do dests+=(-destination "platform=iOS,id=${entry##* }"); done
xcodebuild -project ipad/LocaldrumStage.xcodeproj -scheme LocaldrumStage -configuration Release \
  "${dests[@]}" -derivedDataPath "$DD" -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="$TEAM" build > build/ipad-build.log 2>&1 || { tail -30 build/ipad-build.log; echo "iPad build failed (build/ipad-build.log)"; exit 1; }
APP=$(find "$DD/Build/Products/Release-iphoneos" -maxdepth 1 -name "*.app" | head -1)
for entry in $ipads; do
  id=${entry%% *}
  xcrun devicectl device install app --device "$id" "$APP" >/dev/null && echo "iPad: installed localdrum Stage on $id" \
    || echo "iPad: couldn't install on $id — is Developer Mode on (Settings › Privacy & Security)?"
done
