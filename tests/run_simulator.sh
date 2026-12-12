#!/bin/bash
# Only use a new disposable iPhone. Do not load a developer's saved accounts.
set -euo pipefail
runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
ios = [r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and r["name"].startswith("iOS ") and int(r["version"].split(".")[0]) >= 26]
if not ios:
    sys.exit("An iOS 26 or later simulator runtime is required")
print(max(ios, key=lambda r: tuple(map(int, r["version"].split("."))))["identifier"])')
device=$(xcrun simctl create longBlogSmoke com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime")
trap 'xcrun simctl delete "$device"' EXIT
xcrun simctl bootstatus "$device" -b
root=build/xcode/simulator
unzip -oq "$root/longBlog.ipa" -d "$root"
xcrun simctl install "$device" "$root/Payload/longBlog.app"
bundle=com.longblog.smoke
xcrun simctl launch "$device" "$bundle"
data=$(xcrun simctl get_app_container "$device" "$bundle" data)
mkdir -p "$root/reports"
for attempt in {1..60}; do
  if [ -s "$data/tmp/smoke.json" ]; then
    cp "$data/tmp/"{smoke.json,launch.png,dashboard.png,appearance.png,font.png} "$root/reports/"
    cat "$root/reports/smoke.json"
    exit 0
  fi
  sleep 1
done
xcrun simctl spawn "$device" log show --style compact --last 120s --predicate 'process == "longBlog"' | tail -100
exit 1
