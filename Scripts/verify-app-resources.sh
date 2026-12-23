#!/bin/bash
set -euo pipefail
app="${1:?usage: verify-app-resources.sh path/to/JomonBox.app}"
plist="$app/Info.plist"
expected_version="$(awk '$1 == "MARKETING_VERSION:" { print $2 }' "$(dirname "$0")/../project.yml")"
actual_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
test -n "$expected_version" && test "$actual_version" = "$expected_version" || {
    echo "Version mismatch: expected $expected_version, got $actual_version" >&2
    exit 1
}
echo "Verified app version $actual_version"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" = com.jomonbox.app
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDevelopmentRegion' "$plist")" = ja
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName' "$plist")" = AppIcon
test -f "$app/ja.lproj/Localizable.strings"
test -f "$app/ja.lproj/InfoPlist.strings"
python3 - "$plist" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "rb") as file:
    info = plistlib.load(file)
if info.get("CFBundlePackageType") != "APPL":
    raise SystemExit("Main bundle is not an application")
if not isinstance(info.get("UILaunchScreen"), dict):
    raise SystemExit("Missing or invalid UILaunchScreen dictionary")
if "audio" not in info.get("UIBackgroundModes", []):
    raise SystemExit("Missing background audio mode required for Picture in Picture")
if info.get("ITSAppUsesNonExemptEncryption") is not False:
    raise SystemExit("Missing or invalid ITSAppUsesNonExemptEncryption Boolean (expected false)")
PY
echo "AppIcon, Japanese localization, launch screen and encryption declaration verified in app bundle."

# Also run against the actual extracted, signed TestFlight IPA in Codemagic.
python3 "$(dirname "$0")/verify-python-privacy.py" "$app"
for module in _hashlib _ssl; do
    /usr/bin/codesign --verify --strict "$app/Frameworks/$module.framework"
done
