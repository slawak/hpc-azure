"""Build source ZIPs directly from one Git tree. Never check out or execute PR code."""
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import subprocess
import zipfile


def command(*args):
    return subprocess.check_output(args)


def select_source(repository, event, pr_number):
    if not re.fullmatch(r"[1-9][0-9]{0,9}", pr_number):
        raise ValueError("Supply the number of an open PR")
    if (event["state"] != "open" or event["number"] != int(pr_number)
            or event["base"]["ref"] != "main"
            or event["base"]["repo"]["full_name"] != repository
            or event["head"]["repo"]["full_name"] != repository):
        raise ValueError("Only open same-repository PRs targeting main can produce RCs")
    return event["head"]["sha"]


def source_commit():
    head = command("git", "rev-parse", "HEAD").decode().strip()
    if os.environ["GITHUB_EVENT_NAME"] == "workflow_run":
        if head != os.environ["VALIDATED_COMMIT"]:
            raise ValueError("Checkout does not match the validated main commit")
        return head, None

    number = os.environ["PR_NUMBER"]
    repository = os.environ["GITHUB_REPOSITORY"]
    if not re.fullmatch(r"[1-9][0-9]{0,9}", number):
        raise ValueError("Invalid pull request number")
    pr = json.loads(command("gh", "api", f"repos/{repository}/pulls/{number}"))
    sha = select_source(repository, pr, number)
    # Fetch precisely one ref with a read-only token. Do not persist credentials.
    command("git", "-c", "credential.helper=", "-c", "credential.helper=!gh auth git-credential",
            "fetch", "--no-tags", "--depth=1", "origin", f"refs/pull/{number}/head")
    if command("git", "rev-parse", "FETCH_HEAD").decode().strip() != sha:
        raise ValueError("PR moved while fetching. Restart the dispatch.")
    return sha, number


def read_tree(sha):
    if not re.fullmatch("[0-9a-f]{40}", sha):
        raise ValueError("Expected a complete commit SHA")
    files = {}
    seen = set()
    total = 0
    for entry in command("git", "ls-tree", "-rlz", sha).split(b"\0"):
        if not entry:
            continue
        metadata, raw_path = entry.split(b"\t", 1)
        mode, kind, oid, size = metadata.split()
        name = raw_path.decode("ascii")
        parts = name.lower().split("/")
        if (mode != b"100644" or kind != b"blob" or name.lower() in seen
                or any(not re.fullmatch(r"[a-z0-9._-]+", part) or part.endswith(".")
                       or part in {".git", ".lab", ".terraform"} or part.startswith(".env")
                       for part in parts)
                or re.search(r"\.(sh|bash|zsh|pem|pfx|p12|key|tfstate|tfplan|zip)(\.|$)", name, re.I)
                or re.search(r"\.(tfvars(\.json)?|tfbackend|plan|msi|exe)$", name, re.I)
                or name.lower() == ".codex/config.toml"):
            raise ValueError("Unexpected path, link, executable or sensitive file in release tree")
        seen.add(name.lower())
        total += int(size)
        if total > 128 * 1024 * 1024:
            raise ValueError("Review release size before publishing")
        files[name] = command("git", "cat-file", "blob", oid.decode())
    for manifest in ("mcm/agent/sandbox/Mcm.files.json", "agent/access/Lab.files.json"):
        pins = json.loads(files[manifest])
        if not pins or any(sha256(files[path]).hexdigest() != pin for path, pin in pins.items()):
            raise ValueError(f"Stale runtime hashes in {manifest}")
    return files


def build(sha, number, directory):
    files = read_tree(sha)
    archives = {"hpc-azure.zip": files}
    sccm = {name: data for name, data in files.items() if name.startswith("sccm/")}
    if sccm:
        if "sccm/Build.ps1" not in sccm:
            raise ValueError("Incomplete SCCM source tree")
        archives["hpc-sccm.zip"] = sccm
    elif number is not None:
        raise ValueError("Run 10 candidates require SCCM sources")
    directory.mkdir()
    manifest = {"commit": sha, "pull_request": number, "archives": {}}
    for archive, members in archives.items():
        path = directory / archive
        with zipfile.ZipFile(path, "x") as target:
            for name in sorted(members):
                info = zipfile.ZipInfo(name)  # fixed timestamp for repeatable builds
                info.external_attr = 0o100644 << 16
                target.writestr(info, members[name], compress_type=zipfile.ZIP_DEFLATED)
        with zipfile.ZipFile(path, "r") as check:
            if check.testzip() or check.namelist() != sorted(members):
                raise ValueError("Failed ZIP verification")
        manifest["archives"][archive] = len(members)
    (directory / "SOURCE.json").write_text(json.dumps(manifest, indent=2) + "\n")
    sums = "".join(f"{sha256(p.read_bytes()).hexdigest()}  {p.name}\n" for p in sorted(directory.iterdir()))
    (directory / "SHA256SUMS").write_text(sums)


if __name__ == "__main__":
    commit, pr_number = source_commit()
    build(commit, pr_number, Path(os.environ["RUNNER_TEMP"]) / "hpc-release")
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        print(f"sha={commit}", file=out)
