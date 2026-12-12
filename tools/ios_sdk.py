"""Resolve an iPhoneOS SDK once for both compilation and packaging."""
import os
from pathlib import Path
import re
import subprocess


def select_sdk(fallback, *, xcode=False):
    override = os.getenv("IOS_SDK")
    if override:
        sdk = Path(override).expanduser()
    elif xcode:
        sdk = Path(subprocess.check_output(
            ["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip())
    else:
        sdk = Path(fallback).expanduser()
        installed = {}
        for path in sdk.parent.glob("iPhoneOS*.sdk"):
            match = re.fullmatch(r"iPhoneOS(\d+(?:\.\d+)+)\.sdk", path.name)
            if match and valid_sdk(path):
                installed[tuple(map(int, match[1].split(".")))] = path
        if installed:
            sdk = installed[max(installed)]
    if not valid_sdk(sdk):
        raise SystemExit(f"Missing iPhoneOS SDK at {sdk}. Set IOS_SDK to a device SDK.")
    return sdk.absolute()


def valid_sdk(path):
    return (path / "System/Library/Frameworks/UIKit.framework/Headers/UIKit.h").is_file() and (
        path / "usr/lib/libSystem.tbd").is_file()
