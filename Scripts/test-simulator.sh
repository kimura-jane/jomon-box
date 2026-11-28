#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
device="$(xcrun simctl list devices available -j | python3 -c 'import json,sys; d=json.load(sys.stdin)["devices"]; candidates=[x["udid"] for runtime,devices in sorted(d.items(),reverse=True) if ".iOS-" in runtime for x in devices if x.get("isAvailable") and x["name"].startswith("iPhone")]; print(candidates[0] if candidates else "")')"
if [ -z "$device" ]; then
  echo "No available iPhone simulator runtime"; exit 1
fi
echo "Simulator: $device"
xcodebuild -project JomonBox.xcodeproj -scheme JomonBox -configuration Debug \
  -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
  -derivedDataPath build-simulator -resultBundlePath build-simulator/Diagnostics.xcresult test
