# Run 07 · HPC Pack and AD CS · 20 December 2026

[Plan](../../Run07.md) · [Baseline](../20261220-06/README.md) · [Sanitized timeline](console.txt)

## Final results · 20:18 UTC (21:18 CET)

**Both deployments passed all 30 planned jobs and 182 executions. Both were destroyed. The final scoped inventory was empty.** The original strict certificate profile failed in 07A. The successful CA results use a separate profile with locally distributed certificate revocation lists (CRLs). This distinction matters for production design.

| Question | Observed result | Evidence |
|---|---|---|
| Can the Run 06 result be repeated? | Yes. Nine jobs and 47 task executions on self-signed v1 and v2, including three verified restarts. | [07A tasks](A/jobs.csv) |
| Can that running installation move to an issued certificate? | Yes. Seven additional jobs and 45 task executions passed on v3 after another three restarts. No second installer invocation. | [07A events](A/events.csv) |
| Was the head operational? | Yes. Two running head services, both computes Online/OK, three scheduled workload types per tested generation. | [07A snapshots](A/cluster.json) |
| Did the database services use the intended identity? | All 27 sampled sessions matched the expected head identity in both current and original security contexts. Six of seven catalogs were active in each deployment. | [07A](A/sql-sessions.json) and [07B](B/sql-sessions.json) |
| Did Windows reject the revoked probe? | Both deployments showed three positive Windows chain checks before revocation and three explicit Revoked verdicts afterwards. | [07A](A/events.csv) and [07B](B/events.csv) |
| Was 07B really rebuilt? | Yes. Empty group between deployments, five new VM identities, different head identity and root, fresh credentials and seven empty catalogs. | [Timeline](console.txt) |
| Does CA-first HPC setup and rotation work? | Yes. All five scenarios passed on both CA-issued generations. Three setup receipts and three rotation reboots were recorded. | [07B events](B/events.csv) |

### Combined HPC result

| Scenario | Jobs | Executions | CN01 | CN02 |
|---|---:|---:|---:|---:|
| Explicit CN01 | 9 | 9 | 9 | 0 |
| Explicit CN02 | 9 | 9 | 0 | 9 |
| Scheduler chooses | 4 | 4 | 4 | 0 |
| Eight independent tasks | 4 | 32 | 16 | 16 |
| Parametric sweep | 4 | 128 | 64 | 64 |
| **Total** | **30** | **182** | **93** | **89** |

All 182 executions finished with exit code 0. Across four unpinned test rounds the scheduler chose CN01 for each single task. Those four choices alone cannot establish fairness. The larger jobs demonstrated participation by both computes in every round. The evidence covers functionality and placement. It provides no throughput, scalability or availability guarantee.

### What the cluster does

DC01 supplies DNS and the isolated directory. CA01 stays outside the domain and holds the CA signing key. HN01 runs HPC Pack 2019 Update 3, manages the cluster, schedules jobs and connects to seven Azure SQL catalogs through the private endpoint. CN01 and CN02 execute the tasks. The five VMs run Windows Server 2025 in Sweden Central. The deployments use the same resource group sequentially. No VM has a public IP.

The scheduler's Offline flag on HN01 applies to user job placement. The host remains running. The tests read HpcScheduler and HpcManagement service states from the head, check HpcNodeManager on the computes and request work through the head. A completed job on a compute therefore exercises both the control path and execution path. The head has no additional compute or broker role.

### How to read the evidence

All event times are controller UTC timestamps. A job pair shares the time when both results were recorded. Each CSV task row represents a completed task or sweep iteration. The sweep parent adds no task to the count. An empty requested node means HPC selected the host. The guest compares the reported allocation with the process hostname and checks the Windows process identity separately from the scheduler account. Only a matching account appears as “verified job account”. For the calculation jobs, the guest also checks input uniqueness, completeness and the exact square of each input. A 50/50 split was observed. The test only requires that both nodes participate in each larger job.

Job IDs, request numbers and certificate labels are scoped to one deployment. For example, 07A v1 is self-signed while 07B v1 was issued by a different root. The event CSV replaces certificate identifiers with generation labels. It contains selected receipt fields only. An empty cell means the action did not report that field. No passwords, tokens, private keys, signed certificates, connection strings, cloud account identifiers, raw Terraform output or raw guest logs are included.

Run `python3 verify.py` from this report directory to [cross-check the published evidence](verify.py) offline. The script checks receipts, boot changes, job counts, node allocation, inputs, calculations, service snapshots and SQL counts. It cannot authenticate the original journal or revalidate private certificate data.

## Starting conditions

The renewed access certificate and the handoff had matching expiry times. The group was empty, the probe group denied access and the old Terraform state contained no managed resources. No pending commands remained. The previous private runtime, Terraform log and plan review were archived before initializing a new workspace from 26 manifest-bound sources. The linked Git metadata is inaccessible in this sandbox.

The controller environment used Azure CLI 2.85.0, PowerShell 7.7.1, Terraform 1.17.3, AzureRM 5.16.0 and Random 3.9.1.

The initial local controller suite had 24 PASS lines. Windows crypt32, the Windows PowerShell PFX fixture and the standalone media check were skipped on Linux. Source, workspace and local verification tests passed. Simulations do not count as live jobs.

## 07A · Self-signed baseline and AD CS investigation

[Task evidence](A/jobs.csv) · [Service snapshots](A/cluster.json) · [Controller events](A/events.csv)

Domain completed at 13:49:05. DC01 sealed the HPC OU with zero join quota and all three members passed secure-channel checks. SQL and effective NSGs passed. HN01 prepared seven empty databases with its managed identity. Each installer returned 0 once. HN01 configured the scheduler, with the head offline for user placement. CN01 and CN02 registered and came online without manual fixes. Jobs 1–2 passed on v1, jobs 3–4 after the v2 switch and three reboots, and jobs 5–6 on independent Test. Job 7 landed on CN01. Jobs 8 and 9 distributed 8 and 32 calculations evenly. This reproduced all nine Run 06 jobs and 47 task executions by 15:18:45.

### Strict profile · FAIL

CA01 is a standalone workgroup root with local-only publication. The run removed automatic CDP URL insertion from CA01's publication settings and retained server-side CRL publication. The approval code bound the original CSR, read both pending extensions before and after the edit, and required correct values before approval. The additional diagnostic split the combined Run 06 error into reason codes.

| Request 2 | Before edit | After edit | Signed leaf |
|---|---|---|---|
| Basic Constraints | 0x20003, disabled | 0x30001, critical, DER 30 00 | Absent |
| CRL distribution point | Absent | 0x30000, exact noncritical local URI | Absent |

The first CaIssue stopped with missingBC. A read-only check matched the CSR digest to the controller and local receipt. The CA database and returned DER were identical. The CA disposition was already issued although the local receipt was pending. No new request or second approval took place. The pending edits did not survive issuance. Microsoft documents that [resubmission invokes the policy module](https://learn.microsoft.com/en-us/windows/win32/api/certadm/nf-certadm-icertadmin-resubmitrequest). The precise internal policy decision remains unverified.

### Standalone CA with controller-distributed CRLs · PASS for probe

The local five-VM launcher selects a separate profile. Without that selection, the original profile still rejects this certificate. A v3 X.509 certificate with absent Basic Constraints cannot authorize certificate signing under [RFC 5280 section 4.2.1.9](https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.1.9). The alternative requires an exact five-extension set. Key Usage is critical and permits only digital signature and key encipherment. EKUs are server and client authentication. The six SANs, SKI derived from the leaf, and AKI matching the pinned issuer are checked byte for byte. Extra extensions, CA permissions, alternate endpoints, bad key identifiers and bad signatures fail. The original signed CSR, public key, serial, issuer and trust checks remain in force.

No URL is present for autonomous revocation refresh. The controller transfers a signed, time-checked CRL, checks monotonic updates, installs it in the local machine store and verifies the serial independently of Windows offline chain evaluation. All three guests accepted the probe with CRL 2. Only that probe was revoked. All three then required an explicit Revoked verdict with CRL 3. CaTest completed at 15:41:12. 07A repeated the revoked checks on all three guests during migration and again during the independent test. No probe PFX was produced. This demonstrates controlled offline distribution. It does not prove automatic renewal, continuous service-side revocation enforcement or an enterprise CDP.

### Migration · PASS

Request 3 produced a fresh CA-issued v3. Both switches drained the scheduler, updated CN01 then CN02 then HN01 and confirmed six changed boot markers in total. The exact ticks, role versions and certificate generation labels are in the [event ledger](A/events.csv). Each server passed service, local key, ACL and registry checks. The head checked the cluster registry, SQL mappings and tables. Jobs 10 and 11 passed after migration, followed by jobs 12 and 13 on independent Test. Jobs 14–16 repeated automatic placement on CN01 and the 4/4 and 16/16 splits. All 16 jobs and 92 task executions passed. There was no reinstallation.

### Service identity · sampled

At 16:44:20 the [SQL session sample](A/sql-sessions.json) correlated seven running HPC service processes with established connections to the private SQL endpoint. Across six catalogs, all 13 observed SQL sessions had the expected managed identity SID for both original and current security contexts. No active HPCHAWitness session was observed. Its table, managed identity access and persisted connection were verified separately. Login names did not match the contained user alias. The identity comparison uses the binary SID. This is a point-in-time correlation of SQL-reported host process IDs and local service sockets. Continuous SQL auditing remains open.

## 07A · Workload results by checkpoint

| Completed UTC | Certificate | Test | Job IDs | CN01 | CN02 | Result |
|---|---|---|---|---:|---:|---|
| 14:36:23 | Self-signed v1 | One explicitly targeted job per compute | 1–2 | 1 | 1 | Passed |
| 15:04:22 | Self-signed v2 | First jobs after rotation | 3–4 | 1 | 1 | Passed |
| 15:14:35 | Self-signed v2 | Independent test | 5–6 | 1 | 1 | Passed |
| 15:18:45 | Self-signed v2 | Automatic, eight tasks, sweep | 7–9 | 21 | 20 | Passed |
| 16:19:17 | Issued v3 | First jobs after migration | 10–11 | 1 | 1 | Passed |
| 16:37:12 | Issued v3 | Independent test | 12–13 | 1 | 1 | Passed |
| 16:41:35 | Issued v3 | Automatic, eight tasks, sweep | 14–16 | 21 | 20 | Passed |
| | | **Total** | **16 jobs** | **47** | **45** | **92 exit codes of 0** |

### Installation, switches and reboot evidence

| Host | Initial setup finished | v2 switch → new boot | v3 switch → new boot |
|---|---|---|---|
| CN01 | 14:24:35 | 14:47:26 → 14:49:34 | 16:02:42 → 16:04:45 |
| CN02 | 14:31:19 | 14:50:36 → 14:52:45 | 16:05:49 → 16:07:48 |
| HN01 | 14:15:41 | 14:53:47 → 14:55:42 | 16:08:52 → 16:11:00 |

The controller recorded each pre-switch boot value and required a different value afterwards. Every health check required the expected binary version 6.3.8364.0, installed role, enabled firewall and certificate validation level 2. Certificate checks verified the machine store, private key access and local binding. HN01 also checked the scheduler's cluster binding. The post-reboot SQL checks covered all seven table probes and persisted connections. No local SQL fallback was allowed.

### Teardown and isolation between runs

07A Apply started at 13:10:19. Destroy ran from 16:44:33 to 16:47:43, 3h37m24s after Apply began. Terraform removed 44 resources. A fresh login, zero managed Terraform instances, empty Azure resource and VM lists, empty pending journals and a successful boundary-denial check preceded the second deployment. The controller archived the entire private runtime. The 07B deployment started from a newly initialized workspace. No domain, CA, certificate, SQL schema or installation receipt was carried forward.

## 07B · Direct CA installation

[07B event ledger](B/events.csv)

| UTC | Milestone | Result |
|---|---|---|
| 16:48:44–16:52:59 | Apply | 44 creates. No change or deletion. Five new VM identities and a different head managed identity verified against the archived state. |
| 16:53:07–17:25:15 | Domain | All three members joined, rebooted and passed secure-channel checks. DC01 sealed the directory with zero join quota. |
| 17:25:22–17:29:42 | Security and database preflight | Five effective network rulesets passed. Both computes timed out on direct SQL. The head obtained its identity token and confirmed seven empty catalogs. |
| 17:34:34–17:42:08 | CA installation and readback | No PKI objects published to AD. The CA's readback matched the initial root. Its pin and encoded certificate differ from 07A. |
| 17:45:14–17:50:24 | Positive test | All members received CRL 2. Request 2 issued on the first attempt. All three guests validated the probe. |
| 17:51:16–18:00:18 | Negative test | Revoked the disposable probe, transferred CRL 3 and observed three explicit Revoked verdicts. The CA-first action returned 0 before any HPC installation. |
| 18:00:31–18:12:39 | Install prechecks | Repeated domain, SQL, NSG, root and CRL checks. Mode locked to AD CS. |
| 18:13:48–18:17:33 | CA-issued v1 | Request 3 produced a fresh leaf. The controller compared the issued thumbprint with v1. HN01 staged the key and verified permissions on seven databases. |
| 18:33:56–18:38:36 | HN01 | Setup returned 0 on v1. Health, certificate and seven persisted SQL checks passed. The scheduler was configured. |
| 18:42:58–18:49:30 | Compute setup | CN01 and CN02 both returned 0. All three initial setup receipts identify the CA-issued v1. |
| 18:53:34–18:54:45 | Registration and jobs | Both computes registered. [Jobs 1 and 2](B/jobs.csv) executed on their requested hosts with verified process identity and exit 0. Install returned 0. |
| 19:12:22 | Independent Test | All three members passed checks. The head verified seven databases. Jobs 3 and 4 passed on their requested hosts. |
| 19:14:21–19:16:05 | [Workloads](B/jobs.csv) | Job 5 landed on CN01, job 6 split 4/4 and job 7 split 16/16. All 45 v1 executions passed. [Service snapshots](B/cluster.json) show both head services running and both computes Online/OK for each scenario. |
| 19:24:24–19:30:47 | Issue, stage and drain | Request 4 produced v2. All three guests staged it. HN01 drained the scheduler. |
| 19:31:32–19:33:30 | CN01 | Switched to v2 and confirmed a changed boot marker. |
| 19:34:35–19:36:42 | CN02 | Switched to v2 and confirmed a changed boot marker. |
| 19:37:53–19:39:54 | HN01 | Switched to v2 and confirmed a changed boot marker. |
| 19:40:53–19:49:25 | Verification and resume | All three health and certificate checks passed. HN01 verified seven SQL catalogs, resumed scheduling at 19:48:15 and returned successful jobs 8 and 9. Rotate returned 0. |

### Independent certificate comparison

A separate read of the signed certificates verified each signature against the pinned issuer. Both 07B HPC certificates chain to the same 07B root. Their serials, thumbprints and RSA public keys differ. The two roots, two disposable probes and three CA-issued HPC leaves used seven distinct public keys. Each issued leaf carried the expected five extension types and six SAN entries. The comparison used public certificate data from the private journals. Only the results are published here.

### 07B workload results

[Task evidence](B/jobs.csv) · [Service snapshots](B/cluster.json)

| Completed UTC | Certificate | Test | Job IDs | CN01 | CN02 | Result |
|---|---|---|---|---:|---:|---|
| 18:54:45 | Issued v1 | Targeted after initial setup | 1–2 | 1 | 1 | Passed |
| 19:12:22 | Issued v1 | Independent test | 3–4 | 1 | 1 | Passed |
| 19:16:05 | Issued v1 | Automatic, eight tasks, sweep | 5–7 | 21 | 20 | Passed |
| 19:49:25 | Issued v2 | Targeted after rotation | 8–9 | 1 | 1 | Passed |
| 20:06:42 | Issued v2 | Independent test | 10–11 | 1 | 1 | Passed |
| 20:11:07 | Issued v2 | Automatic, eight tasks, sweep | 12–14 | 21 | 20 | Passed |
| | | **Total** | **14 jobs** | **46** | **44** | **90 exit codes of 0** |

Both automatic jobs ran on CN01. The two multi-task jobs each split 4/4. Both 32-input sweeps split 16/16. All six service snapshots show a running scheduler and management service, HN01 reserved for its head role and both computes Online/OK.

### 07B service identity

At 20:14:26 the [second SQL sample](B/sql-sessions.json) found seven HPC service processes and 14 sessions across six catalogs. The current and original SID of all 14 matched the new head identity. The witness again had no active session. All seven catalog probes and persisted mappings had passed at 20:04:19. The final live preflight reconfirmed Entra-only SQL administration, TLS 1.2, an approved private endpoint, disabled public SQL access and all five effective NSG checks.

### 07B cleanup and cost window

Destroy started at 20:14:36 and completed at 20:17:43. Terraform removed 44 resources and retained zero managed instances. After a fresh login, separate Azure resource and VM queries both returned zero by 20:18:00. Check returned 0 at 20:18:08, confirmed the empty scope and verified access denial for the probe group. No pending commands remained. The authorized group and access allocation were left in place.

Apply to completed destruction took 3h28m59s for 07B and 7h06m23s across both deployments. These elapsed windows include provisioning and removal. Actual charges were unavailable. The planned runs retained the preceding certificate for recovery until teardown. Neither rollback nor retirement of an HPC leaf was exercised. Only disposable probes were revoked.

## Implementation changes

- **CA-first entry point.** The previous local launcher required an existing self-signed deployment. CaTestFirst explicitly selects the AD CS path on an uninstalled domain and rejects changing a running installation's mode.
- **Request diagnostics.** A generic error in Run 06 hid the failing certificate field. Separate error codes, checks of the pending extension flags and a read-only comparison with the CA database identified exactly where the issued profile differed.
- **Local revocation distribution.** CA01 publishes a signed CRL locally. The controller distributes it over the existing protected management path. The Windows guests must verify the CRL and independently evaluate the chain. Unknown or offline revocation status does not count as Revoked.
- **SQL session sampling.** The additional read-only action limits output to aggregate counts. It excludes the querying session and correlates running HPC services with established private SQL connections. No database grants were added for this observation.
- **Regression coverage.** The expanded local suite produced 25 PASS lines. Negative fixtures include unexpected CA rights, wrong authority key identifier, incorrect critical usage, unexpected extensions, foreign CRL location, altered signature and changed pending extension values.

## Production assessment

Both deployment paths passed their functional acceptance tests. The evidence supports a pilot using this isolated single-head configuration and the exact standalone profile described above. Production sign-off remains open. Each switch required a scheduler drain and three reboots. The run did not measure uninterrupted service or preserve a running job across a switch.

The next priority is to put a disposable CA and a representative peer in a separate test environment. Require the intended Basic Constraints and a reachable CRL distribution point in the final signed leaf before installing HPC. Verify unattended CRL refresh, simulate a stale distribution point and capture actual HPC connection behavior before and after revoking the disposable peer. Keep the current compatibility profile separate so a failed strict issuance remains visible.

| Remaining question | What would establish it |
|---|---|
| Can clients refresh revocation information without this controller? | Operate a monitored, reachable CRL distribution service, test freshness and outages, and exercise renewal before expiry. |
| Will the HPC service reject a revoked peer during a real connection? | Use a separate isolated peer and capture an actual rejected handshake. The current negative test uses the Windows chain engine and a disposable probe. |
| Does this architecture tolerate head or CA outages? | Test redundant service paths and recovery under controlled failure. This experiment uses one head and one standalone CA. |
| Are service identities continuously attributable? | Retain approved SQL audit records, sample the witness during an active operation and correlate activity over time. |
| Does the team have a production recovery procedure? | Rehearse rollback and certificate retirement, test key recovery, and document change windows, monitoring and ownership. |

