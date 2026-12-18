#!/usr/bin/env python3
"""Check protected capability files against the recorded source baseline.

This verifies repository inputs only. It does not inspect a signed app or prove
that a team is authorized to use an Apple capability.
"""

from __future__ import annotations

import hashlib
import json
import plistlib
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BASELINE = ROOT / "Docs/Compliance/CD_DUAL_PROFILE_Baseline.json"
PROJECT = ROOT / "CrazyDashboard.xcodeproj/project.pbxproj"
PROTECTED_SOURCE_FILES = (
    "PTSpeed/PTSpeed.entitlements",
    "xp400WidgetExtension.entitlements",
    "xp400watch Watch App/xp400watch Watch App.entitlements",
    "PTSpeed/Info.plist",
)
ERRORS: list[str] = []


def require(condition: bool, message: str) -> None:
    if not condition:
        ERRORS.append(message)


def git_blob_sha(path: Path) -> str:
    data = path.read_bytes()
    header = f"blob {len(data)}\0".encode("ascii")
    return hashlib.sha1(header + data).hexdigest()


if not BASELINE.is_file():
    print(f"Missing baseline: {BASELINE.relative_to(ROOT)}", file=sys.stderr)
    sys.exit(2)

baseline = json.loads(BASELINE.read_text(encoding="utf-8"))
expected_files = baseline.get("currentProtectedFiles") or baseline.get("protectedFiles", {})
for relative_path in PROTECTED_SOURCE_FILES:
    expected = expected_files.get(relative_path)
    path = ROOT / relative_path
    require(expected is not None, f"Baseline has no current hash for {relative_path}")
    require(path.is_file(), f"Missing protected file: {relative_path}")
    if expected is not None and path.is_file():
        require(
            git_blob_sha(path) == expected,
            f"Protected capability file changed: {relative_path}",
        )

project_text = PROJECT.read_text(encoding="utf-8") if PROJECT.is_file() else ""
for relative_path in PROTECTED_SOURCE_FILES[:3]:
    require(
        relative_path in project_text,
        f"Formal target configuration no longer references {relative_path}",
    )

info_path = ROOT / "PTSpeed/Info.plist"
if info_path.is_file():
    info = plistlib.loads(info_path.read_bytes())
    forbidden_provider_keys = {
        "QWeatherHost",
        "QWeatherKeyID",
        "QWeatherPrivateKey",
        "QWeatherProjectID",
    }
    for key in sorted(forbidden_provider_keys):
        require(key not in info, f"Provider credential field remains in app Info.plist: {key}")

if ERRORS:
    print("Release capability source guard failed:")
    for error in ERRORS:
        print(f"- {error}")
    sys.exit(1)

print("Protected release entitlement inputs match the recorded baseline.")
