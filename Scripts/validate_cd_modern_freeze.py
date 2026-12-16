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
# BB review: the complete baseline project is an unchanged ordered
# subsequence of the approved project. Exactly 121 inserted lines
# declare one fixed PTools reference and 14 app-only product links.
# No target membership, source/build settings, signing or entitlement
# modifications. These are exact reviewed blobs, NOT wildcard exceptions.
BASE_PROJECT_BLOB = "da2a7f63681b3da39e27dd64193a1ad23e9c9b0d"
APPROVED_PROJECT_BLOBS = ("433d8957ed5346b05fa047cb3679dc2919e1f69b",)


def validate(root, manifest, expected_base, approved_project_blobs=()):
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
    # Review every project representation independently. A checked-in
    # permitted dependency delta must not hide a staged or unstaged
    # membership/signing edit, missing file, mode change or symlink.
    try:
        baseline_mode, _, baseline_blob = git("ls-tree", base, "--", PROJECT).decode().split("\t", 1)[0].split()
        allowed = {baseline_blob, *approved_project_blobs}
        head_mode, _, head_blob = git("ls-tree", "HEAD", "--", PROJECT).decode().split("\t", 1)[0].split()
        index_mode, index_blob, stage = git("ls-files", "-s", "--", PROJECT).decode().split("\t", 1)[0].split()
        working = root / PROJECT
        if (baseline_mode != "100644" or head_mode != baseline_mode or
                index_mode != baseline_mode or stage != "0" or
                working.is_symlink() or not working.is_file() or
                working.stat().st_mode & 0o111):
            failures.append("project file identity/mode changed; review protected target membership")
        else:
            working_blob = git("hash-object", "--no-filters", str(working)).decode().strip()
            if not {head_blob, index_blob, working_blob}.issubset(allowed):
                failures.append("unreviewed project configuration changed; review protected target membership")
    except (subprocess.CalledProcessError, ValueError, OSError):
        failures.append("project identity could not be verified")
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
    baseline_project = subprocess.check_output(
        ["git", "rev-parse", f"{BASELINE}:{PROJECT}"], cwd=root
    ).decode().strip()
    if baseline_project != BASE_PROJECT_BLOB:
        raise SystemExit("project baseline does not match the reviewed source")
    failures = validate(root, manifest, BASELINE, APPROVED_PROJECT_BLOBS)
    if failures:
        raise SystemExit("\n".join(failures))
    print(f"PASS: {len(manifest['protected'])} protected paths unchanged; project matches baseline or exact reviewed dependency-only blob")


if __name__ == "__main__":
    main()
