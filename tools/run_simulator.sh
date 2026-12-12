#!/bin/bash
# Rebuild and update the same local development app without resetting its data.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app && "$(xcode-select -p)" == /Library/Developer/CommandLineTools ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
python=build/venv/bin/python
if [[ ! -x "$python" ]]; then python=python3; fi
"$python" tools/build_xcode.py --simulator
out=build/xcode/interactive
bundle=com.longblog.localdev
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
unzip -q "$out/longBlog.ipa" -d "$tmp"
app="$tmp/Payload/longBlog.app"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")" = "$bundle"
if [[ ! -s "$out/udid" ]]; then
  bash tools/create_simulator.sh longBlogDev > "$out/udid"
fi
device=$(cat "$out/udid")
xcrun simctl bootstatus "$device" -b
xcrun simctl terminate "$device" "$bundle" >/dev/null 2>&1 || true
xcrun simctl install "$device" "$app"
xcrun simctl launch "$device" "$bundle"
developer=${DEVELOPER_DIR:-$(xcode-select -p)}
if [[ -d "$developer/../Applications/DeviceHub.app" ]]; then
  open "$developer/../Applications/DeviceHub.app"
  echo "Select longBlogDev in Device Hub ($device)."
else
  open -a Simulator --args -CurrentDeviceUDID "$device"
fi
