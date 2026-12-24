# Run 09 · Dedicated HPC client · 22 December 2026

[Procedure](../../Run09.md) · [Sanitized timeline](console.txt) · All times UTC

## Result

**Partial v1 result. The lab was destroyed and Azure returned an empty inventory at 15:03 UTC.** HN01 and CL01 independently verified three jobs submitted from CL01. The negative account created no job, but the scheduler fault was ambiguous. Run 09 therefore failed its authorization criterion. The controller withheld rotation. There is no v2 evidence or complete ClientExport bundle.

| Check | Observed | Target |
|---|---|---|
| Head jobs and task executions | 7 jobs, 45 executions | 14 jobs, 90 executions |
| CL01 jobs and task executions | 3 jobs, 3 executions | 10 jobs, 86 executions |
| [Total](partial/jobs.csv) | **10 jobs, 48 executions** | **24 jobs, 176 executions** |
| [Role-specific files](partial/versions.csv) | 16 on v1, all build 6.3.8364.0 with hash and signature checks | 32 across both generations |
| [Client installation](partial/client-install.json) | Client Utilities only, setup code 0, validation mode 2, no server services or HPC private key | Same receipt under both generations |
| [Trust](partial/trust.json) | Root initially untrusted, trusted query succeeded later. Disposable client probe accepted with CRL 3 and revoked with CRL 4. Active v1 leaf accepted. | Both generations and rotation |
| [SQL identity](partial/sql-sessions.json) | All 11 active sessions matched the HN01 identity. Seven catalogs checked, five active. | A verified sample per generation |
| Cleanup | Test accounts disabled, HPC role removed, WFP audit setting restored. Azure inventory and Terraform managed count both zero. | Empty group |

[Submissions](partial/submissions.csv) and [network events](partial/network.csv) cover job 8 pinned to CN01, job 9 pinned to CN02 and job 10 automatically placed on CN01. All 48 executions finished with exit code 0. CL01 Multi and Sweep were not run. The two large head jobs both used both computes.

The [partial evidence](partial/) comes from allowlisted fields in the private journal. It excludes cloud identifiers, user and certificate identifiers, secrets, raw event logs and infrastructure state. Run `python3 verify.py` here to check internal consistency. The script cannot authenticate the original journal or certify Run 09. The complete exporter correctly rejected the run twice.

## What remains to prove

1. Capture a definitive scheduler authorization error for the negative account. Distinguish it from authentication, connectivity and service availability failures. Retain the existing rotation gate.
2. Reproduce the client session with a reliable limited logon, protected transport and job receipt recovery. Direct RunAs failed to obtain a service ticket. The successful user jobs used temporary limited tasks. The execution context changed between the untrusted and trusted queries.
3. Run all five CL01 scenarios per certificate, sample SQL after each complete round, verify the three rotation reboots and collect the full two-generation export.

The checkout includes the effective NSG parser fix, DC group lookup, certificate diagnostics, empty-job handling, related tests and updated source hashes. The temporary task adapter and supplemental diagnostic branch remain in the private runtime. The checkout alone does not reproduce those two interventions. The resource group and access registration belong to the operator. Operator-side access revocation and group deletion are outside this run’s scoped identity.

## Deployment

The operator supplied branch `codex/local-lab-run-09-client` and revision `35292d0`. The sandbox could not read the linked Git metadata. Initialize verified the 36 handoff files. The handoff recorded license acceptance. There is no automatic teardown. Allow at least 20 minutes for removal.

Azure CLI 2.85.0, PowerShell 7.7.1, Terraform 1.17.3, AzureRM 5.16.0 and Random 3.9.1.

At 07:30 Check found zero scoped resources and verified HTTP 403 AuthorizationFailed on the boundary group. The complete plan had 36 Azure entries in Sweden Central and 14 local password resources, all creates. The saved plan matched its reviewed SHA-256. With operator approval, Apply started at 07:31:29, 32 seconds after the plan timestamp.

| Planned scope | Reviewed configuration |
|---|---|
| Compute | DC01, CA01, HN01, CN01 and CN02 on Standard_D4s_v5. CL01 on Standard_D2as_v7. Secure Boot and vTPM on all six. |
| SQL | Three S0, three S1 and one S3. Entra-only authentication, TLS minimum 1.2, private DNS and private endpoint. Public SQL disabled. Only HN01 allowed to TCP 1433. |
| Network | Six static private NICs, two subnets and two NSGs. One public IP for outbound NAT. RDP and WinRM denied. CL01 has domain access and scheduler TCP 443, 5800, 5801, 5802, 5969 and 5999. Other internal paths denied. Web and activation egress allowed. |

## Timeline and interventions

- 07:35:48 UTC · Apply succeeded with 50 additions, zero changes and zero deletions.

- 07:36:10 UTC · `Domain` returned 1.
The effective NSG response repeated the first port in the singular field alongside the full array. Updated the verifier to require the complete expected array and accept its first value as an echo. The local verification suite passed, including incomplete and conflicting selectors. No Azure rule changed.

- 08:18:45 UTC · `Domain` returned 0.
All six effective NSGs passed. Domain checks passed for all three servers. DC01 sealed the client delegation and verified the directory. CL01 passed ClientMember. See the [journal timeline](events.csv) for recorded guest actions.

- 08:57:30 UTC · `CaTestFirst` returned 0.
Both computes passed SQL isolation and HN01 passed SqlProbe. CA01 installation and readback passed. All three cluster members validated the disposable probe before revocation and detected its revocation after CRL distribution.

- 09:51:37 UTC · `Install` returned 0.
All three server setups returned zero. HN01 confirmed registration and the first pair of pinned jobs on v1.

- 10:09:54 UTC · `Test` returned 0.

- 10:14:37 UTC · `Workloads` returned 0.

- 10:22:23 UTC · `ClientInstall` returned 1.

The v1 server checks recorded three verified build 6.3.8364.0 files per role instance. All seven head jobs passed. CL01 setup returned 0 and ClientCheck verified seven client files, validation mode 2, firewall and a timeout to SQL. HN01 then failed in the directory group lookup with ExtendedTypeSystemException. Switched DirectoryEntry calls to PSBase and passed ClientJobs.Tests.ps1. The retry used the stored setup receipt.

- 10:29:05 UTC · `ClientInstall` returned 1.

- 10:34:17 UTC · `ClientInstall` returned 1.

- 10:39:45 UTC · `ClientInstall` returned 1.

Retries at 10:23, 10:29 and 10:34 reused the receipt. The SID path and a binary SID search both failed during LDAP access on HN01. Logging the base exception type and HRESULT identified DirectoryServicesCOMException 0x80072020. The revised controller asks DC01 to read tokenGroups for both pinned identities before HN01 compares the groups to HPC membership. No privilege change. The first simulated transport test caught a DC request before target validation. Moved target validation ahead of the request. ClientDomain, ClientSetup, ClientJobs and the 25-route ClientRemote tests passed.

- 10:46:33 UTC · `ClientInstall` returned 1.

- 10:54:58 UTC · `ClientInstall` returned 1.

- 11:02:55 UTC · `ClientInstall` returned 1.

DC01 verified the accounts but Get-ADUser failed to retrieve tokenGroups. A base read on each verified DN with a second object SID check succeeded. HN01 then confirmed the role. CL01 reported an AggregateException on the first untrusted query. The 10:55 retry identified a WebException with TLS trust and an inner AuthenticationException. Neither failure provided an explicit root verdict. The next check required an explicit exception or a trust failure with the actual cached scheduler peer, matching v1 and CA pins and only UntrustedRoot from Windows. The issuer is an in-memory chain candidate, never installed by this check.

- 11:30:41 UTC · `ClientInstall` returned 1.

At 11:11:30 the original HPC request failed TLS trust. The Windows chain of its cached peer matched v1 and the pinned CA, with UntrustedRoot as the sole status. CL01 accepted its disposable probe and reported Revoked after CA01 revoked it. The active v1 leaf passed. The trusted Get-HpcJob then failed with a socket exception. CL01 had reported TCP reachability to HN01 on 443, 5802 and 5999. Read-only diagnostics use a private controller copy with the same inventory, lock, deadline and guest account.

Two socket-observer attempts failed in diagnostic handling, then an endpoint-only filter found no port in the exception. A polling observer saw HTTPS established and socket error 10054. HN01 had no matching failed logon in the sample. Both DNS names failed during WCF connection setup. The managed RunAs process returned 0x8009030E on a service ticket request, and creation of its user CMS key failed.

A temporary limited scheduled task under the same account failed to log on and timed out. Task Scheduler returned 2147943785 and the Security log showed status 0xC000015B, logon type 4. No task or process remained. With SeBatchLogonRight added temporarily to the exact local SID assignment on CL01, the ticket request succeeded. The task wrapper removes the task and restores the original right. The scheduler query still returned an exception.

The limited logon connected using the HPC scheduler COM client, created a non-exportable user key and returned exactly `Cannot find any job.` from Get-HpcJob for both the empty account and a nonexistent diagnostic name. Only that specific empty result is handled, with a second connection check for trust. ClientSetup and ClientJobs simulations passed. The private runtime uses a temporary limited task for CL01 user operations. The machine-bound CMS envelope protects the Windows logon, and the per-user envelope protects the scheduler credential. The task runs as the expected user, checks the token again and returns its own PID for job correlation. This differs from direct Azure RunAs. The initial negative TLS query ran under direct RunAs.

- 12:38:20 UTC · `ClientInstall` returned 1.

- 12:59:01 UTC · `ClientInstall` returned 0.
At 12:38 the successful empty-result connection reached cleanup, where FinalReleaseComObject failed on the managed wrapper. Guarded COM release with IsComObject and used IDisposable when available. ClientInstall then passed at 12:59 with the original code 0 receipt.

- 13:23:17 UTC · `ClientTest` returned 1.

ClientTest stopped at 13:23. ClientDenyKey passed, but the scheduler error was not an accepted authorization verdict. A first read-only query on HN01 failed using the process environment. Loading the HPC module from the machine configuration succeeded. At 13:27 HN01 returned exactly seven finished jobs. No match for the negative intent, no job owned by either test user, one direct User assignment for the submitter and no membership for the other account. There was no pending guest command.

Read-only Get-HpcJob and scheduler Connect calls under the negative account returned an ambiguous FaultException. The first fault parser expected a numeric code and failed on FaultCode. The revised parser confirmed the wording allows both authorization and availability failures. HN01 recorded Windows logon events but no definitive authorization decision in the sampled logs. No negative retry. The private controller resumed only the independent authorized scenarios after reconciliation, retaining the negative intent and withholding round completion. Rotation stays blocked.

The checkout controller test suite finished with 35 PASS lines at 13:49. The optional media, Windows crypt32 and Windows PowerShell PFX checks were skipped. These offline tests do not cover the temporary limited task adapter on Windows.

- 14:09:15 UTC · `ClientTest` returned 1.

At 14:09 the first authorized submit returned no usable task response. WFP capture ended. HN01 independently found one matching job, ID 8, and eight finished jobs total. Exactly one job belonged to the submitter. CL01 recovered the original process marker and read back ID 8, Pin1, Finished, CN01, input 1 and square 1. The wrapper now refreshes task status after the running state ends to avoid a stale result. The cause of the missing response is unconfirmed. The launcher resumed by name without resubmitting.

- 14:53:45 UTC · `ClientTest` returned 1.

The second supplemental pass completed Pin1, Pin2 and Automatic. Each job has a fresh CL01 submit process, independent HN01 and CL01 readbacks and a distinct Windows event 5156 to HN01 TCP 5999. The task wrapper checked the ordinary account token. The private controller reserved 36 minutes before beginning each additional scenario for the scenario, SQL sample and cleanup. It stopped before Multi and Sweep to leave time for SQL and teardown. ClientCaptureEnd succeeded. The round remained incomplete.

- 14:56:42 UTC · `SqlSessions` returned 0.

- 14:56:49 UTC · `ClientExport` returned 1.

- 14:59:56 UTC · `ClientCleanup` returned 0.

- 15:00:02 UTC · `ClientExport` returned 1.

- 15:03:07 UTC · `Destroy` returned 0.

- 15:03:12 UTC · `Check` returned 0.


The final Terraform receipt recorded 50 destroyed entries. The scoped Check repeated the explicit 403 boundary test. Independent Azure queries for resources and VMs returned zero with no continuation. No pending guest command or Terraform-managed instance remained. Apply start to completed Destroy took 7 h 31 min 38 s.

## Offline verification

The agent suite stopped at VS50Plan. The first invocation lacked Terraform on PATH. The second used the lab binary, Terraform 1.17.3, which the separate VisualStudio50 test rejected because it requires exactly 1.11.4. VS50Preflight and Workspace passed separately. The Run 09 file manifest matched all 36 checkout sources. The public subset passed [verify.py](verify.py). A scan compared the report files to the 14 generated passwords and private identifiers and found no matches.
