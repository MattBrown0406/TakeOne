#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
device="${1:?Pass the UDID of a booted test iPhone Simulator}"
scratch_dir="$(mktemp -d)"
trap 'rm -rf "$scratch_dir"' EXIT
# A dedicated bundle identifier isolates this fixture from any installed Take One library.
bundle="studio.takeone.audit.run$(date +%s)$$"
xcodebuild -project TakeOne.xcodeproj -scheme TakeOne -configuration Debug \
  -destination "id=$device" -derivedDataPath "$scratch_dir" CODE_SIGNING_ALLOWED=NO TAKEONE_BUNDLE_ID="$bundle" build
xcrun simctl install "$device" "$scratch_dir/Build/Products/Debug-iphonesimulator/TakeOne.app"
trap 'xcrun simctl uninstall "$device" "$bundle" || true; rm -rf "$scratch_dir"' EXIT
container="$(xcrun simctl get_app_container "$device" "$bundle" data)"
root="$container/Library/Application Support/TakeOne"
SIMCTL_CHILD_TAKEONE_RELAUNCH_ROOT="$root" SIMCTL_CHILD_TAKEONE_RENDER_CASE=Capture Checks/render-on-simulator.sh "$device"
for launch in 1 2; do
  xcrun simctl launch "$device" "$bundle"
  python3 - "$root" <<'PYTHON'
import json
import pathlib
import sys
import time

root = pathlib.Path(sys.argv[1])
for _ in range(150):
    catalog = root / "Library.json"
    if catalog.is_file():
        cuts = json.loads(catalog.read_text())["cuts"]
        if len(cuts) == 1 and not list((root / "PendingRecordings").glob("*.json")):
            cut = cuts[0]
            assert cut["name"] == "Simulator relaunch fixture"
            original = root / "Media" / cut["clips"][0]["file"]
            assert original.is_file() and original.stem.lower() == cut["id"].lower()
            break
    time.sleep(0.2)
else:
    sys.exit("The launched app did not recover the original recording.")
PYTHON
  xcrun simctl terminate "$device" "$bundle"
done
echo "Verified two app launches and recovery of a pending take in the installed app."
