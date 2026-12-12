#!/usr/bin/env python3
"""Build the mixed Swift 6 / Objective-C arm64 app with a full Xcode install."""
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

import yaml

from ios_sdk import select_sdk

ROOT = Path(__file__).resolve().parents[1]


def build():
    config = yaml.safe_load((ROOT / "project.yaml").read_text())
    sdk = select_sdk(config["sdk"], xcode=True)
    print(f"Building against {sdk}", flush=True)
    target = f"arm64-apple-ios{config['min_ios']}"
    output = ROOT / "build" / "xcode"
    output.mkdir(parents=True, exist_ok=True)
    name = config["name"]
    archive = output / f"{name}.ipa"
    run = subprocess.check_call
    swift = ["xcrun", "swiftc", "-target", target, "-sdk", str(sdk)]
    clang = ["xcrun", "clang", "-target", target, "-isysroot", str(sdk),
             "-fobjc-arc", "-fmodules", "-O2", "-DLB_SWIFT_TERMINAL=1",
             "-I", str(ROOT / "src"), *config["cflags"]]
    with tempfile.TemporaryDirectory(dir=output) as directory:
        temp = Path(directory)
        app = temp / "Payload" / f"{name}.app"
        app.mkdir(parents=True)
        core = temp / "LongBlogCore.o"
        header = temp / "LongBlogCore-Swift.h"
        run([*swift, "-swift-version", "6", "-O", "-whole-module-optimization",
             "-parse-as-library", "-module-name", "LongBlogCore",
             "-emit-objc-header-path", header, "-emit-object",
             *sorted((ROOT / "src/Swift").glob("*.swift")), "-o", core])
        objects = [core]
        for pattern in config["sources"]:
            for source in sorted(ROOT.glob(pattern)):
                obj = temp / f"{source.name}.o"
                run([*clang, "-I", temp, "-c", source, "-o", obj])
                objects.append(obj)
        frameworks = [arg for framework in config["frameworks"] for arg in ("-framework", framework)]
        run([*swift, "-emit-executable", *objects, *frameworks, "-lobjc", "-o", app / name])
        for resource in config["resources"]:
            source = ROOT / resource
            if source.is_dir():
                shutil.copytree(source, app / source.name)
            else:
                shutil.copy2(source, app / source.name)
        info = dict(config["info"], CFBundleIdentifier=config["bundle_id"],
                    CFBundleName=name, CFBundleDisplayName=config["display_name"],
                    CFBundleExecutable=name, CFBundlePackageType="APPL",
                    CFBundleInfoDictionaryVersion="6.0", CFBundleVersion=str(config["build"]),
                    CFBundleShortVersionString=config["version"], MinimumOSVersion=config["min_ios"],
                    CFBundleSupportedPlatforms=["iPhoneOS"], UIDeviceFamily=[1],
                    LSRequiresIPhoneOS=True)
        (app / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
        run(["codesign", "--force", "--sign", "-", "--timestamp=none", app])
        run(["codesign", "--verify", "--strict", app])
        run(["/usr/bin/ditto", "-c", "-k", "--keepParent", app.parent, temp / archive.name])
        (temp / archive.name).replace(archive)
    print(archive)


if __name__ == "__main__":
    build()
