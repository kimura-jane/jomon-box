#!/bin/bash
set -euo pipefail
app="${1:?usage: verify-app-resources.sh path/to/JomonBox.app}"
plist="$app/Info.plist"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" = com.jomonbox.app
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDevelopmentRegion' "$plist")" = ja
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName' "$plist")" = AppIcon
test -f "$app/ja.lproj/Localizable.strings"
test -f "$app/ja.lproj/InfoPlist.strings"
echo "AppIcon and Japanese localization verified in app bundle."
