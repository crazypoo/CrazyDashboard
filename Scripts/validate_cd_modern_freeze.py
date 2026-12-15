#!/usr/bin/env python3
"""Fail closed on changed protected Git blobs or untracked additions in BLE/OBD."""
import json
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parent.parent
manifest = json.loads((root / "docs/planning/CD_MODERN_FREEZE_BASELINE.json").read_text())
base = manifest["baseline"]
def git(*args):
    return subprocess.check_output(["git", *args], cwd=root)
protected = {item["path"]: item["sha"] for item in manifest["protected"]}
def frozen(path):
    return path in protected or path.startswith(("Global/BLE/", "Global/OBD/"))
failures = []
for path, sha in protected.items():
    actual = git("rev-parse", f"{base}:{path}").decode().strip()
    if actual != sha:
        failures.append("manifest baseline mismatch: " + path)
for args in [("diff", "--name-only", "-z", "--no-renames", base, "HEAD"),
             ("diff", "--name-only", "-z", "--no-renames", "--cached", "HEAD"),
             ("diff", "--name-only", "-z", "--no-renames"),
             ("ls-files", "--others", "--exclude-standard", "-z")]:
    for path in git(*args).decode().split("\0"):
        if frozen(path):
            failures.append("protected path changed: " + path)
# Project membership and cross-directory command paths require explicit review.
for args in [("diff", "--name-only", base, "HEAD"),
             ("diff", "--name-only", "--cached", "HEAD"),
             ("diff", "--name-only")]:
    if git(*args, "--", "CrazyDashboard.xcodeproj/project.pbxproj").strip():
        failures.append("project configuration changed; review protected target membership before updating baseline")
if failures:
    raise SystemExit("\n".join(sorted(set(failures))))
print(f"PASS: {len(protected)} protected paths unchanged; project file unchanged")
