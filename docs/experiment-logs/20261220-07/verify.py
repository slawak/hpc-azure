"""Cross-check published Run 07 evidence with Python 3. No network access."""
import csv
import json
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent
COMPUTES = {"CN01", "CN02"}
MEMBERS = COMPUTES | {"HN01"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def verify(label, expected_jobs, expected_tasks, switches):
    folder = ROOT / label
    with (folder / "events.csv").open() as stream:
        events = list(csv.DictReader(stream))
    with (folder / "jobs.csv").open() as stream:
        tasks = list(csv.DictReader(stream))
    snapshots = json.loads((folder / "cluster.json").read_text())

    def select(action):
        return [e for e in events if e["action"] == action]

    for action in ("Setup", "CheckIssued", "CheckRevoked"):
        rows = select(action)
        repetitions = 3 if label == "A" and action == "CheckRevoked" else 1
        require(Counter(e["node"] for e in rows) == {n: repetitions for n in MEMBERS}, action)
        if action == "Setup":
            require(all(e["code"] == "0" and e["certificate"] == "v1" for e in rows), action)
        else:
            require(all(e["ready"] == "True" and e["certificate"] == "probe" for e in rows), action)
    changes = select("Switch")
    require([e["node"] for e in changes] == ["CN01", "CN02", "HN01"] * switches, "switch order")
    for change in changes:
        boot = next(e for e in select("Boot") if e["node"] == change["node"] and e["utc"] > change["utc"])
        require(boot["phase"] == change["phase"] and int(boot["boot"]) > int(change["boot"]), "reboot")

    ids = {int(t["job_id"]) for t in tasks}
    require(ids == set(range(1, expected_jobs + 1)) and len(tasks) == expected_tasks, "totals")
    require(len(snapshots) == 6, "workload snapshots")
    for s in snapshots:
        require(s["scheduler"] == "HN01" and s["head_state"] == "Offline" and
                s["services"] == {"HpcScheduler": "Running", "HpcManagement": "Running"}, "head")
        require({(c["name"], c["state"], c["health"]) for c in s["computes"]} ==
                {(n, "Online", "OK") for n in COMPUTES}, "computes")
    for job in sorted(ids):
        rows = [t for t in tasks if int(t["job_id"]) == job]
        mode, gen = rows[0]["scenario"], rows[0]["generation"]
        split = Counter(t["hostname"] for t in rows)
        for t in rows:
            require(t["generation"] == gen and t["scenario"] == mode and
                    t["hostname"] == t["allocated_node"] in COMPUTES and
                    t["identity"] == "verified job account" and t["state"] == "Finished" and
                    t["exit_code"] == "0", f"job {job}")
        if mode == "Pinned":
            require(len(rows) == 1 and rows[0]["requested_node"] == rows[0]["hostname"], "target")
        else:
            count = {"Automatic": 1, "Multi": 8, "Sweep": 32}[mode]
            require(any((s["job_id"], s["generation"], s["mode"]) == (job, gen, mode)
                        for s in snapshots), "snapshot")
            require(sorted(int(t["input"]) for t in rows) == list(range(1, count + 1)), "inputs")
            require(all(not t["requested_node"] and int(t["input"]) ** 2 == int(t["square"])
                        for t in rows), "calculation")
            require(len(split) == min(count, 2), "distribution")
            print(label, gen, job, mode, dict(split))
    samples = json.loads((folder / "sql-sessions.json").read_text())[0]["result"]["samples"]
    require(len(samples) == 7 and all(s["sid_matches"] == s["sessions"] for s in samples), "SQL SID")
    print(label, len(ids), "jobs,", len(tasks), "executions,", len(changes), "reboots,",
          sum(s["sessions"] for s in samples), "matched SQL sessions")


if __name__ == "__main__":
    verify("A", 16, 92, 2)
    verify("B", 14, 90, 1)
