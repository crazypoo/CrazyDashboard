#!/usr/bin/env python3
"""Synthetic Git repository tests; no real vehicle files or credentials."""
import copy
import subprocess
import tempfile
import unittest
from pathlib import Path
from validate_cd_modern_freeze import validate


class FreezeGateTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.git("init", "-q")
        self.git("config", "user.name", "Freeze test")
        self.git("config", "user.email", "freeze@example.invalid")
        self.protected = ["Global/BLE/core.swift", "Global/OBD/core.swift", "Global/auth.swift"]
        for path in self.protected + ["CrazyDashboard.xcodeproj/project.pbxproj", "UI.swift"]:
            self.write(path, "baseline\n")
        self.write(".gitignore", "*.ignored\n")
        self.git("add", ".")
        self.git("commit", "-qm", "baseline")
        self.base = self.git("rev-parse", "HEAD")
        self.manifest = {"baseline": self.base, "protected": [
            {"path": p, "sha": self.git("rev-parse", f"HEAD:{p}")} for p in self.protected]}

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root).decode().strip()

    def write(self, path, text):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)

    def check(self, manifest=None, approved_project_blobs=()):
        return validate(self.root, manifest if manifest is not None else self.manifest,
                        self.base, approved_project_blobs)

    def test_clean_and_ui_change(self):
        self.assertEqual(self.check(), [])
        self.write("UI.swift", "ordinary UI")
        self.assertEqual(self.check(), [])

    def test_unstaged_and_staged_hidden_by_worktree(self):
        self.write(self.protected[0], "changed")
        self.assertTrue(self.check())
        self.git("add", self.protected[0])
        self.write(self.protected[0], "baseline\n")
        self.assertTrue(self.check())

    def test_committed_change(self):
        self.write(self.protected[2], "changed")
        self.git("add", ".")
        self.git("commit", "-qm", "change")
        self.assertTrue(self.check())

    def test_rename(self):
        self.git("mv", self.protected[0], "Global/renamed.swift")
        self.assertTrue(self.check())

    def test_untracked_and_ignored_additions(self):
        self.write("Global/OBD/new.swift", "new")
        self.assertTrue(self.check())
        (self.root / "Global/OBD/new.swift").unlink()
        self.write("Global/BLE/generated.ignored", "new")
        self.assertTrue(self.check())

    def test_project_membership(self):
        self.write("CrazyDashboard.xcodeproj/project.pbxproj", "changed")
        self.assertTrue(self.check())

    def test_exact_reviewed_project_delta_does_not_allow_other_changes(self):
        project = "CrazyDashboard.xcodeproj/project.pbxproj"
        self.write(project, "baseline\nreviewed dependency only\n")
        approved = self.git("hash-object", project)
        self.assertTrue(self.check())
        self.git("add", project)
        self.git("commit", "-qm", "reviewed dependency")
        self.assertEqual(self.check(approved_project_blobs=(approved,)), [])
        self.write(project, "baseline\nreviewed dependency only\nchanged membership\n")
        self.assertTrue(self.check(approved_project_blobs=(approved,)))
        self.git("add", project)
        self.write(project, "baseline\nreviewed dependency only\n")
        self.assertTrue(self.check(approved_project_blobs=(approved,)))
        self.git("reset", "-q", "HEAD", "--", project)
        self.assertEqual(self.check(approved_project_blobs=(approved,)), [])
        self.write(self.protected[0], "changed protected file")
        self.assertTrue(self.check(approved_project_blobs=(approved,)))

    def test_manifest_incomplete_duplicate_or_wrong_baseline(self):
        manifest = copy.deepcopy(self.manifest)
        manifest["protected"].pop(0)
        self.assertTrue(self.check(manifest))
        manifest = copy.deepcopy(self.manifest)
        manifest["protected"].append(manifest["protected"][0])
        self.assertTrue(self.check(manifest))
        manifest["baseline"] = "wrong"
        self.assertTrue(self.check(manifest))

    def test_hidden_index_flags(self):
        self.git("update-index", "--assume-unchanged", self.protected[0])
        self.assertTrue(self.check())
        self.git("update-index", "--no-assume-unchanged", self.protected[0])
        self.git("update-index", "--skip-worktree", self.protected[1])
        self.assertTrue(self.check())


if __name__ == "__main__":
    unittest.main()
