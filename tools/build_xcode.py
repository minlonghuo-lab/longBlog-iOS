#!/usr/bin/env python3
"""Build the mixed Swift 6 / Objective-C arm64 app with a full Xcode install."""
import argparse
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

import yaml

from ios_sdk import select_sdk

ROOT = Path(__file__).resolve().parents[1]


def build(*, objc_only=False, simulator_smoke=False, simulator=False):
    config = yaml.safe_load((ROOT / "project.yaml").read_text())
    for_simulator = simulator or simulator_smoke
    if for_simulator:
        sdk = Path(subprocess.check_output(
            ["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"], text=True).strip())
    else:
        sdk = select_sdk(config["sdk"], xcode=True)
    print(f"Building against {sdk}", flush=True)
    if not for_simulator and sdk.resolve().name != Path(config["sdk"]).name:
        print(f'Using installed SDK instead of {Path(config["sdk"]).name}', flush=True)
    target = f"arm64-apple-ios{config['min_ios']}"
    output = ROOT / "build" / "xcode"
    if for_simulator:
        target += "-simulator"
        output = output / ("simulator" if simulator_smoke else "interactive")
    if objc_only:
        output = output / "objc"
    output.mkdir(parents=True, exist_ok=True)
    name = config["name"]
    archive = output / f"{name}.ipa"
    run = subprocess.check_call
    swift = ["xcrun", "--sdk", str(sdk), "swiftc", "-target", target, "-sdk", str(sdk)]
    clang_driver = ["xcrun", "clang", "-target", target, "-isysroot", str(sdk)]
    clang = [*clang_driver,
             "-fobjc-arc", "-fmodules", "-O2", f"-DLB_SWIFT_CORE={int(not objc_only)}",
             "-I", str(ROOT / "src"), *config["cflags"]]
    # File Provider adds FinderInfo to .app directories in synced workspaces.
    # Stage and sign outside the workspace, then publish only the finished IPA.
    with tempfile.TemporaryDirectory() as directory:
        temp = Path(directory)
        app = temp / "Payload" / f"{name}.app"
        app.mkdir(parents=True)
        objects = []
        if not objc_only:
            core = temp / "LongBlogCore.o"
            header = temp / "LongBlogCore-Swift.h"
            run([*swift, "-swift-version", "6", "-O", "-whole-module-optimization",
                 "-parse-as-library", "-module-name", "LongBlogCore",
                 "-emit-objc-header-path", header, "-emit-object",
                 *sorted((ROOT / "src/Swift").glob("*.swift")), "-o", core], cwd=temp)
            objects.append(core)
        patterns = list(config["sources"])
        if simulator_smoke:
            patterns.append("tests/SimulatorSmoke.m")
        for pattern in patterns:
            for source in sorted(ROOT.glob(pattern)):
                obj = temp / f"{source.name}.o"
                run([*clang, "-I", temp, "-c", source, "-o", obj])
                objects.append(obj)
        frameworks = [arg for framework in config["frameworks"] for arg in ("-framework", framework)]
        linker = clang_driver if objc_only else [*swift, "-emit-executable"]
        if for_simulator:
            bundle = "com.longblog.smoke" if simulator_smoke else "com.longblog.localdev"
            # A hand-linked simulator app has no default Keychain access group.
            identifier = f"LOCALDEV01.{bundle}"
            entitlements = temp / "simulator.entitlements"
            entitlements.write_bytes(plistlib.dumps({
                "application-identifier": identifier,
                "keychain-access-groups": [identifier],
            }))
            # Simulator reads emulated iOS entitlements from the Mach-O section.
            for argument in ("-sectcreate", "__TEXT", "__entitlements", entitlements):
                linker.extend(["-Xlinker", argument])
        run([*linker, *objects, *frameworks, "-lobjc", "-o", app / name])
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
        if for_simulator:
            info.update(CFBundleIdentifier=bundle, CFBundleSupportedPlatforms=["iPhoneSimulator"])
        (app / "Info.plist").write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
        run(["codesign", "--force", "--sign", "-", "--timestamp=none", app])
        run(["codesign", "--verify", "--strict", app])
        with tempfile.TemporaryDirectory(dir=output) as staging:
            packed = Path(staging) / archive.name
            # AppleDouble sidecars added by ditto after signing invalidate the
            # sealed resources when the IPA is extracted with unzip.
            run(["/usr/bin/ditto", "-c", "-k", "--norsrc", "--noextattr", "--noacl",
                 "--keepParent", app.parent, packed])
            check = temp / "unpacked"
            run(["/usr/bin/unzip", "-q", packed, "-d", check])
            run(["codesign", "--verify", "--strict", check / "Payload" / app.name])
            packed.replace(archive)
    print(archive)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--objc-only", action="store_true", help="Check the Minis source path with Apple clang")
    mode.add_argument("--simulator-smoke", action="store_true", help="Build isolated UI fixtures on Apple silicon")
    mode.add_argument("--simulator", action="store_true", help="Build the interactive app for an Apple silicon simulator")
    build(**vars(parser.parse_args()))
