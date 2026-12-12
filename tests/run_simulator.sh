#!/bin/bash
# Only use a new disposable iPhone. Do not load a developer's saved accounts.
set -euo pipefail
device=
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"; if [[ -n "${device:-}" ]]; then xcrun simctl delete "$device"; fi' EXIT
device=$(bash tools/create_simulator.sh longBlogSmoke)
xcrun simctl bootstatus "$device" -b
root=build/xcode/simulator
unzip -q "$root/longBlog.ipa" -d "$tmp"
xcrun simctl install "$device" "$tmp/Payload/longBlog.app"
bundle=com.longblog.smoke
xcrun simctl launch "$device" "$bundle"
data=$(xcrun simctl get_app_container "$device" "$bundle" data)
mkdir -p "$root/reports"
for attempt in {1..60}; do
  if [ -s "$data/tmp/smoke.json" ]; then
    cp "$data/tmp/"{smoke.json,launch.png,dashboard.png,appearance.png,font.png,devices.png} "$root/reports/"
    cat "$root/reports/smoke.json"
    exit 0
  fi
  sleep 1
done
xcrun simctl spawn "$device" log show --style compact --last 120s --predicate 'process == "longBlog"' | tail -100
exit 1
