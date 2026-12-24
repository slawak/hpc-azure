"""Cross-check only the published v1 subset. Never certifies a complete Run 09."""
import csv
import json
from collections import Counter, defaultdict
from pathlib import Path

if not __debug__:
    raise SystemExit("Run without -O to enable evidence checks.")
root = Path(__file__).parent / "partial"


def rows(name):
    with (root / name).open(encoding="utf-8-sig", newline="") as stream:
        return list(csv.DictReader(stream))


def read(name):
    return json.loads((root / name).read_text(encoding="utf-8-sig"))


jobs = defaultdict(list)
for row in rows("jobs.csv"):
    assert row["generation"] == "v1" and row["state"] == "Finished"
    assert row["exit_code"] == "0"
    assert row["hostname"] == row["allocated_node"] in {"CN01", "CN02"}
    jobs[int(row["job_id"])].append(row)
modes = ["Pin1", "Pin2"] * 2 + ["Automatic", "Multi", "Sweep", "Pin1", "Pin2", "Automatic"]
assert set(jobs) == set(range(1, 11))
for number, mode in enumerate(modes, 1):
    tasks = jobs[number]
    count = {"Multi": 8, "Sweep": 32}.get(mode, 1)
    assert len(tasks) == count
    if count > 1:
        assert len({t["hostname"] for t in tasks}) == 2
    for task in tasks:
        assert task["scenario"] == mode
        assert task["origin"] == ("HN01" if number <= 7 else "CL01")
        if mode.startswith("Pin"):
            assert task["requested_node"] == task["hostname"] == "CN0" + mode[-1]
        if number <= 4:
            assert task["input"] == task["square"] == ""
        else:
            assert int(task["input"]) ** 2 == int(task["square"])
    if number > 4:
        assert sorted(int(t["input"]) for t in tasks) == list(range(1, count + 1))

submissions = rows("submissions.csv")
network = rows("network.csv")
for group in [submissions, network]:
    assert sorted(int(r["job_id"]) for r in group) == [8, 9, 10]
    assert all(r["generation"] == "v1" for r in group)
for sub in submissions:
    net = next(r for r in network if r["job_id"] == sub["job_id"])
    assert sub["scenario"] == modes[int(sub["job_id"]) - 1]
    assert sub["owner"] == sub["run_as"] == "submitter"
    assert sub["independent_readback"] == "True" and sub["state"] == "Finished"
    assert net["source"] == sub["origin"] == "CL01"
    assert net["destination"] == sub["scheduler"] == "HN01"
    assert net["event_id"] == "5156" and net["tcp_port"] == "5999"
    start, end = int(net["start_unix"]), int(net["end_unix"])
    assert start <= int(net["event_unix"]) <= end
    assert start - 120 <= int(sub["submitted_unix"]) <= end + 120

versions = rows("versions.csv")
assert Counter(r["node"] for r in versions) == {"HN01": 3, "CN01": 3, "CN02": 3, "CL01": 7}
assert len({(r["node"], r["file"]) for r in versions}) == 16
for r in versions:
    assert r["generation"] == "v1" and r["sha256_verified"] == "True"
    assert r["version"] == "6.3.8364.0"
    assert r["role"] == {"HN01": "HN", "CL01": "Client"}.get(r["node"], "CN")
sql = read("sql-sessions.json")
assert len({r["catalog"] for r in sql["catalogs"]}) == len(sql["catalogs"]) == 7
assert all(r["sessions"] == r["sid_matches"] >= 0 for r in sql["catalogs"])
assert sum(r["sessions"] for r in sql["catalogs"]) == sql["sessions"] == 11
trust = read("trust.json")
assert trust["probe_before"] == "Issued" and trust["probe_after"] == "Revoked"
assert trust["crl_before"] < trust["crl_after"] and trust["initial_untrusted_root_denied"]
assert trust["unauthorized_submission_denied"] is None and not trust["rotation_tested"]
client = read("client-install.json")
assert client["cleaned"] and not client["complete_run"]
assert client["role"] == "Client" and client["code"] == 0 and client["validation"] == 2
print("Partial v1 evidence consistent: 10 jobs, 48 executions, 16 files, 11 SQL sessions.")
