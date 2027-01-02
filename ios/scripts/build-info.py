"""Xcode build phase: what a nightly build was made from, and the settings pages of that night's apps.

Reads FMC_KIT_JSON (the firmware kit's KIT.json) and FMC_APPS_DIR (the apps checkout) from the build settings and
writes into the app bundle:
  BuildInfo.json                              read by App/Model/BuildInfo.swift
  SettingsPages/<apps|figos>/<slug>/settings.html  read by StoreApps.loadSettingsPage
Neither set (a release build): nothing is written, and the bundle has neither.
"""
import datetime
import json
import os
import pathlib
import shutil
import subprocess
import sys


def commit(path):
    try:
        return subprocess.run(["git", "-C", str(path), "rev-parse", "HEAD"], capture_output=True, text=True,
                              check=True).stdout.strip() or None
    except (OSError, subprocess.CalledProcessError):
        return None


def main():
    env = os.environ
    bundle = pathlib.Path(env["TARGET_BUILD_DIR"]) / env["UNLOCALIZED_RESOURCES_FOLDER_PATH"]
    kit_path, apps_dir = env.get("FMC_KIT_JSON", ""), env.get("FMC_APPS_DIR", "")
    info_file, pages_dir = bundle / "BuildInfo.json", bundle / "SettingsPages"
    # a release build after a nightly one in the same DerivedData must not keep the nightly's files
    if info_file.exists():
        info_file.unlink()
    if pages_dir.exists():
        shutil.rmtree(pages_dir)
    if not kit_path and not apps_dir:
        return 0
    bundle.mkdir(parents=True, exist_ok=True)
    info = {
        "nightly": "FMC_NIGHTLY" in env.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "").split(),
        "built": datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z"),
        "companion_commit": commit(env["SRCROOT"]),
    }
    if kit_path:
        kit = json.loads(pathlib.Path(kit_path).read_text())
        info["kit"] = {k: kit[k] for k in ("date", "sdk_nightly", "stub", "loader_version") if k in kit}
    if apps_dir:
        apps = pathlib.Path(apps_dir)
        info["apps_commit"] = commit(apps)
        copied = 0
        for kind in ("apps", "figos"):
            for page in sorted((apps / kind).glob("*/settings.html")):
                target = pages_dir / kind / page.parent.name / "settings.html"
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(page, target)
                copied += 1
        print(f"build-info: {copied} settings pages from {apps} at {info['apps_commit']}")
    info_file.write_text(json.dumps(info, indent=2) + "\n")
    print(f"build-info: {info_file}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
