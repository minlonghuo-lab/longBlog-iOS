#!/bin/bash
# Print only the UDID so callers can keep development and smoke devices separate.
set -euo pipefail
name=${1:?Expected a simulator name}
runtime=$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
ios = [r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"] and r["name"].startswith("iOS ") and int(r["version"].split(".")[0]) >= 26]
if not ios:
    sys.exit("An iOS 26 or later simulator runtime is required")
print(max(ios, key=lambda r: tuple(map(int, r["version"].split("."))))["identifier"])')
xcrun simctl create "$name" com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$runtime"
