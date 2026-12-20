# Run 06 · Prove HPC installation and certificate rotation

**Primary result.** Install HPC Pack 2019 Update 3 once, run real jobs on CN01 and CN02 using self-signed v1, change to a fresh self-signed v2 on the same cluster, reboot all three HPC members and run new jobs on both computes. Save this result before investigating the CA. Report CA issuance and the additional v3 rotation separately.

[Run 07 proposal](Run07.md) · [Operator preparation](../agent/LocalCodex.md) · [Run 05 evidence](experiment-logs/20261220-05/README.md) · [Acceptance checklist](Abnahme.md)

## Before spending

Use a fresh operator-approved five-VM allocation and private runtime with the same reviewed sources on both sides. Keep CA01 outside AD, DC01 for DNS and AD, HN01 as the only SQL client and CN01/CN02 as computes. Keep the existing private SQL, policy, identity, network and license checks. The HPC certificate choice has no effect on Azure sign-in or SQL TLS.

Run the controller suite, the source, workspace and local verification tests, plus the launcher's offline provider tests. If an isolated Windows Server 2025 fixture is available, prioritize the [Windows PFX bridge](../tests/WindowsPfx.Tests.ps1) and the [full media check](../tests/Media.Tests.ps1). The VM key import, Microsoft signatures, actual installer and HPC service authentication remain live risks. Run 05 demonstrated administrator access and IMDS token acquisition. It never installed the head or proved HPC service access.

## Paid run

Use individual actions, inspect each exit code and retain raw logs privately. The operator sets the window. In a four-hour window reserve about 20 minutes for cleanup. Run 05 took roughly 38 minutes from Apply to Domain completion. Installation and rotation durations remain unmeasured.

| Order | Launcher action | Evidence before continuing |
|---|---|---|
| 1 | `Check`, then `Initialize` once, then `Plan` | Empty assigned group, boundary denial, intended five private VMs and seven databases. Review saved plan. |
| 2 | `Apply`, then `Domain` | Record UTC start. Verify DC, exact HPC membership, disabled join privileges and secure channels. |
| 3 | `InstallWithCaPrep` | SQL/NSG checks precede setup. The optional CA worker overlaps installation. Require phase v1, signed 8364 media, setup 0 or 3010 with a boot change, role binaries 6.3.8364.0, services ready, seven database mappings and table probes, healthy compute membership and two successful jobs. |
| 4 | `Rotate` | Different v2 thumbprint, drain, switch CN01 then CN02 then HN01, confirm three new boots, matching guest and cluster bindings, verify SQL, resume, prove two new jobs. Require phase v2. |
| 5 | `Test` | Independently reopen v2, repeat health, bindings, database checks and both jobs. Save the primary result. |
| 5a | `Workloads` | On the stable cluster, submit one unpinned task, eight independent tasks in one job and one parametric sweep with 32 inputs. Verify all squares, task identities, allocations and exit codes. Require both computes in each larger job. |
| 6 | `CaTest` if time permits | Audit AD, verify pinned root and probe, three positive chains, revocation, higher CRL and three explicit Revoked verdicts. A failure ends this optional branch. |
| 7 | `RotateCa` only after successful CaTest, then `Test` | Issue a separate v3 with a new key. Require the same three boot and binding changes plus fresh jobs after rotation and independent test. No setup rerun. |
| 8 | `Destroy`, then `Check` on every outcome | Reconcile both pending command files first. Confirm zero ARM resources, managed instances and commands, fresh authentication and boundary denial. Preserve operator resources. |

Use `Install` instead of `InstallWithCaPrep` to skip concurrent preparation or resume only the HPC work. Both start self-signed on a fresh local domain. `Full` is a shorter unattended self-signed run through Rotate and Test with teardown. It leaves no optional CA window. The separate `All` action remains a final rerun for the older retirement workflow.

## What counts as proof

For every job pair record UTC, generation, job ID, requested node, allocation, hostname, process identity, state and exit code. The scheduler must return two distinct fresh IDs, one per healthy compute, matching host and allocation, `HPCLAB\hpcjob`, Finished and exit 0. Keep HN01 offline for scheduling. Cross-check the setup receipts and the pre/post switch boot values, health, certificate store, private key access, local registry and cluster SSL thumbprints. Record whether v1 and v2 differ and whether all bindings agree. Do not copy private keys, credentials, IDs from Azure, PFXs, state or raw logs into the repository.

Record installation, self-signed rotation, independent retest, CA probe, CA rotation and cleanup as separate outcomes. Four distinct successful jobs across v1 and v2 are the minimum functional proof. The independent v2 Test adds two more. Simulations do not count as live evidence. The proof covers a binding change with the old certificate retained for recovery. Retirement, rejection of stale peers and a service-level SQL identity audit remain separate hardening work.

The [extended tests](../src/guest/Cluster.ps1) request resource counts without specifying hosts. Each subtask prints its input and square. [Add-HpcTask](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/add-hpctask?view=hpc19-ps) replaces the sweep placeholder with the input index. [Get-HpcTask](https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/get-hpctask?view=hpc19-ps) returns subtasks with their parent. Only completed calculations count. The head runs the scheduler and management services. Its Offline state excludes it from user task placement.

## Failure and recovery

- **SQL and setup.** Install checks effective NSGs, private SQL settings, both compute isolation probes and seven empty catalogs. Prepare then proves HN01's managed identity permissions. If the head fails, distinguish token and catalog errors from the installer authentication provider, media, key access and service errors. Check the protected setup logs, processes and installation receipt. Never rerun an ambiguous installer, wipe initialized catalogs or fall back to local SQL. Resume Install from the same journal once safe.
- **Concurrency.** One launcher owns the lock. After the domain and SQL checks a PowerShell worker may audit DC01 and prepare CA01, including the pending probe request. It cannot change trust or bindings on HPC members. The launcher waits for the worker before releasing the lock. A terminal worker failure is reported separately. Inspect both `.lab/<lab>/` and its `ca/` subdirectory for state, evidence and pending commands. Reconcile unresolved commands before further actions. Never launch competing controllers. Treat any unexpected AD publication or scope violation as a safety incident.
- **CA profile.** The [pending request adjustment](../src/guest/Issuance.ps1) uses [certutil -setextension](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/certutil#setextension) for critical end-entity Basic Constraints and the exact local file CDP. Check what Windows actually signs. Preserve the request ID, key and receipt. No second approval, partial CA adoption or profile exception. If the optional probe fails, keep the v2 results, run Test on v2 if safe and proceed to cleanup.
- **Switch failure.** Inspect the journal, boot markers, active bindings and pending operations. Resume Rotate for v2 or RotateCa for v3 after reconciliation. Rollback restores v1 from a v2 attempt. RollbackCa restores retained self-signed v2 after a partial or completed v3 switch without requiring the issuer service. Verify both jobs after recovery. Keep the v2 key available. Do not call Retire or All in this sequence.
