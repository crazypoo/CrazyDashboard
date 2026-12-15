#!/usr/bin/env python3
"""Fail closed on protected paths, project membership and manifest drift."""
import hashlib
import json
import subprocess
from pathlib import Path

BASELINE = "fa1eeda54ffbb5748cc1b9eb20817e6591b5d219"
MANIFEST_BLOB = "9b0eb0079ef5b359c549e334d33b905d17ce3f89"
PREFIXES = ("Global/BLE/", "Global/OBD/")
PROJECT = "CrazyDashboard.xcodeproj/project.pbxproj"


def validate(root, manifest, expected_base):
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=root)

    base = manifest["baseline"]
    if base != expected_base:
        return ["unauthorized baseline change"]
    entries = manifest["protected"]
    protected = {item["path"]: item["sha"] for item in entries}
    failures = []
    if len(protected) != len(entries):
        failures.append("duplicate protected manifest path")

    def frozen(path):
        return path in protected or path.startswith(PREFIXES)

    baseline_paths = set(git("ls-tree", "-r", "--name-only", "-z", base).decode().split("\0"))
    for path in sorted(baseline_paths):
        if path.startswith(PREFIXES) and path not in protected:
            failures.append("missing protected manifest path: " + path)
    for path, sha in protected.items():
        try:
            actual = git("rev-parse", f"{base}:{path}").decode().strip()
        except subprocess.CalledProcessError:
            failures.append("missing baseline path: " + path)
            continue
        if actual != sha:
            failures.append("manifest baseline mismatch: " + path)
    for args in [("diff", "--name-only", "-z", "--no-renames", base, "HEAD"),
                 ("diff", "--name-only", "-z", "--no-renames", "--cached", "HEAD"),
                 ("diff", "--name-only", "-z", "--no-renames"),
                 ("ls-files", "--others", "--exclude-standard", "-z"),
                 ("ls-files", "--others", "--ignored", "--exclude-standard", "-z")]:
        for path in git(*args).decode().split("\0"):
            if frozen(path):
                failures.append("protected path changed: " + path)
            if path == PROJECT:
                failures.append("project configuration changed; review protected target membership")
    # A locally hidden tracked change must not silently bypass the diff check.
    for entry in git("ls-files", "-v", "-z").decode().split("\0"):
        if len(entry) > 2 and (entry[0].islower() or entry[0] == "S"):
            path = entry[2:]
            if frozen(path) or path == PROJECT:
                failures.append("protected index flag hides changes: " + path)
    return sorted(set(failures))


def main():
    root = Path(__file__).resolve().parent.parent
    raw = (root / "docs/planning/CD_MODERN_FREEZE_BASELINE.json").read_bytes()
    blob = hashlib.sha1(f"blob {len(raw)}\0".encode() + raw).hexdigest()
    if blob != MANIFEST_BLOB:
        raise SystemExit("freeze manifest changed; explicit baseline authorization required")
    manifest = json.loads(raw)
    failures = validate(root, manifest, BASELINE)
    if failures:
        raise SystemExit("\n".join(failures))
    print(f"PASS: {len(manifest['protected'])} protected paths unchanged; project file unchanged")


if __name__ == "__main__":
    main()
