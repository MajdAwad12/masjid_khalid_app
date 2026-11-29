"""Validate the Codemagic patch checkout against the signed iOS 1.0.0+4 base."""

import argparse
import json
from pathlib import Path
import re
import subprocess

from ios_release import BUNDLE_ID, read_plist, require


# From Shorebird release 1023969 and its verified Codemagic xcarchive (7cc32c2).
TARGET = "1.0.0+4"
FLUTTER_REVISION = "cc79b76ba7eb2c04e277f651d7c198d9a20d5426"
XCODE_BUILD = "17F113"
SDK_BUILD = "23F81a"


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def prepare(target, release_info):
    release = json.loads(release_info.read_text(encoding="utf-8"))["data"]["release"]
    require(target == TARGET and release["version"] == target
            and release["id"] == 1023969 and release["platform_statuses"]["ios"] == "active"
            and release["flutter_version"] == "3.50.0" and release["flutter_revision"] == FLUTTER_REVISION,
            "The selected Shorebird release or Flutter revision differs from the iOS base.")
    require(output("xcodebuild", "-version").splitlines() == ["Xcode 26.6", f"Build version {XCODE_BUILD}"]
            and output("xcrun", "--sdk", "iphoneos", "--show-sdk-build-version") == SDK_BUILD,
            "Xcode or the iPhoneOS SDK differs from the signed iOS base.")
    # Use Git object IDs so the guard also works in a shallow CI checkout.
    require(output("git", "rev-parse", "HEAD:ios") == "21d3ec58fc05c715deb58fecac63baed40fb9d4a"
            and output("git", "hash-object", "pubspec.lock") == "6f94b7fcd12e0e69e9f9b82e993061c6d26d96f6",
            "Tracked iOS inputs or locked Flutter plugins differ from the release commit.")
    # Flutter also reads the manifest when regenerating Xcode settings. Set its
    # fallback in this disposable iOS checkout before the first pub get.
    manifest = Path("pubspec.yaml")
    text = manifest.read_text(encoding="utf-8")
    field = re.compile(r"^version: (\d+\.\d+\.\d+)\+\d+$", re.M)
    require(field.findall(text) == [target.split("+")[0]], "Unexpected Flutter marketing version.")
    manifest.write_text(field.sub(f"version: {target}", text), encoding="utf-8")


def check_archive(target, path):
    info = read_plist(path)
    version = f"{info.get('CFBundleShortVersionString')}+{info.get('CFBundleVersion')}"
    require(version == target == TARGET and info.get("CFBundleIdentifier") == BUNDLE_ID
            and info.get("DTXcodeBuild") == XCODE_BUILD and info.get("DTSDKBuild") == SDK_BUILD,
            f"Unexpected Runner archive metadata: {version}, Xcode {info.get('DTXcodeBuild')}, SDK {info.get('DTSDKBuild')}.")
    print(f"Verified Runner {version}, Xcode {XCODE_BUILD}, SDK {SDK_BUILD}.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["prepare", "check-archive"])
    parser.add_argument("target")
    parser.add_argument("file", type=Path)
    args = parser.parse_args()
    if args.action == "prepare":
        prepare(args.target, args.file)
    else:
        check_archive(args.target, args.file)
