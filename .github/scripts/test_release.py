"""Offline release checks. No GitHub token, remote, credentials or signing key."""
from contextlib import chdir
from hashlib import sha256
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(chdir(self.enterContext(TemporaryDirectory())))
        release.command("git", "init", "--quiet")
        self.script = Path("Invoke-Lab.ps1")
        self.script.write_bytes(b"throw 'must never execute'")
        pins = {str(self.script): sha256(self.script.read_bytes()).hexdigest()}
        for name in ("mcm/agent/sandbox/Mcm.files.json", "agent/access/Lab.files.json"):
            path = Path(name)
            path.parent.mkdir(parents=True)
            path.write_text(json.dumps(pins))

    def tree(self):
        release.command("git", "add", "-A")
        return release.command("git", "write-tree").decode().strip()

    def test_snapshot_and_rc(self):
        main = self.tree()
        with self.assertRaises(ValueError):
            release.build(main, "42", Path("forbidden"))
        Path("sccm").mkdir()
        Path("sccm/Build.ps1").write_bytes(b"throw 'do not execute PR scripts'")
        pr = self.tree()
        self.script.write_bytes(b"local dirty state")
        Path("credential.pem").write_bytes(b"untracked")
        release.build(main, None, Path("stable"))
        self.assertFalse(Path("stable/hpc-sccm.zip").exists())
        release.build(pr, "42", Path("rc"))
        release.build(pr, "42", Path("repeat"))
        with ZipFile("rc/hpc-azure.zip") as full:
            self.assertEqual(full.read("Invoke-Lab.ps1"), b"throw 'must never execute'")
            self.assertNotIn("credential.pem", full.namelist())
            self.assertFalse(any(name.startswith(".git/") for name in full.namelist()))
        with ZipFile("rc/hpc-sccm.zip") as package:
            self.assertEqual(package.namelist(), ["sccm/Build.ps1"])
        sums = Path("rc/SHA256SUMS").read_text()
        self.assertEqual(sums, Path("repeat/SHA256SUMS").read_text())
        for line in sums.splitlines():
            digest, name = line.split("  ")
            self.assertEqual(sha256(Path("rc", name).read_bytes()).hexdigest(), digest)
        source = json.loads(Path("rc/SOURCE.json").read_text())
        self.assertEqual((source["commit"], source["pull_request"]), (pr, "42"))

    def test_reject_unsafe_inputs(self):
        for name in ["link.txt", "wrapper.sh.template", "secret.pem", "lab.tfstate", "operator.tfvars"]:
            with self.subTest(name=name):
                path = Path(name)
                if name == "link.txt":
                    path.symlink_to(self.script)
                else:
                    path.write_bytes(b"forbidden")
                with self.assertRaises(ValueError):
                    release.read_tree(self.tree())
                path.unlink()
        self.script.write_bytes(b"stale hash")
        with self.assertRaisesRegex(ValueError, "Stale runtime hashes"):
            release.read_tree(self.tree())

    def test_dispatch(self):
        repo = "owner/repo"
        pr = {"state": "open", "number": 42, "base": {"ref": "main", "repo": {"full_name": repo}},
              "head": {"repo": {"full_name": repo}, "sha": "a" * 40}}
        self.assertEqual(release.select_source(repo, pr, "42"), "a" * 40)
        for number in ("42\n", "-1", "43", "../42", "1;exit"):
            with self.assertRaises(ValueError):
                release.select_source(repo, pr, number)
        for target, key, value in [(pr, "state", "closed"), (pr["base"], "ref", "other"),
                                   (pr["head"]["repo"], "full_name", "fork/repo")]:
            with patch.dict(target, {key: value}), self.assertRaises(ValueError):
                release.select_source(repo, pr, "42")
        with patch.dict("os.environ", {"GITHUB_EVENT_NAME": "workflow_dispatch",
                                      "GITHUB_REPOSITORY": repo, "PR_NUMBER": "42"}), \
                patch.object(release, "command", side_effect=[b"main", json.dumps(pr), b"", b"b" * 40]), \
                self.assertRaisesRegex(ValueError, "PR moved"):
            release.source_commit()


if __name__ == "__main__":
    unittest.main()
