# Run 06 · Sweden Central · 20 December 2026

**HPC PASS · Cleanup PASS.** One installation, three verified reboots, two certificate generations and nine successful scheduler jobs. All 47 task executions finished with exit code 0 under `HPCLAB\hpcjob`. The separate CA probe failed. [Task results](jobs.csv) · [Head and compute snapshots](cluster.json) · [Sanitized timeline](console.txt) · [Run procedure](../../Run06.md) · [Acceptance checklist](../../Abnahme.md)

| Live scenario | Job IDs | CN01 tasks | CN02 tasks |
|---|---|---:|---:|
| Pinned to CN01 | 1, 3, 5 | 3 | 0 |
| Pinned to CN02 | 2, 4, 6 | 0 | 3 |
| Scheduler chooses the host | 7 | 1 | 0 |
| Eight tasks in a single job | 8 | 4 | 4 |
| Parametric sweep | 9 | 16 | 16 |

## Deployment and provenance

The operator completed initialization, planning and deployment before handoff. No quota changes were needed. The saved Terraform log confirms 44 additions, zero changes and zero deletions. The subsequent group inventory contained 34 Azure resources. The operator verified five running VMs, seven online SQL databases, SQL security, private endpoint and five effective NSGs. A live VM query confirmed five Standard_D4s_v5 hosts (size from state) on Windows Server 2025 Datacenter Gen2 image 26100.34034.261209.

At handoff, all 26 checkout files matched the reviewed manifest. The runtime PowerShell files matched as well. Six Terraform files differ in the scoped runtime, which uses the existing operator-owned group. The sandbox cannot read the linked Git metadata to verify the commit. Tools were PowerShell 7.7.1, Azure CLI 2.85.0, Terraform 1.17.3, AzureRM 5.16.0 and Random 3.9.1.

Apply started at 08:44 UTC. The suggested cleanup start was at 12:24 UTC and agent authentication expires at 16:40 UTC. All times below are UTC.

## Domain · PASS (04–04d)

Domain finished in 33m37s. DC01 promoted and rebooted. HN01, CN01 and CN02 each joined hpc.test and reported a changed boot and ready membership. Seal and DirectoryCheck passed with quota zero, restricted HPC membership and join privileges removed. All three setup account checks confirmed secure channels and SQL resolution to 10.77.1.10.

## Network · PASS (05)

InstallWithCaPrep confirmed Entra-only SQL administration, TLS 1.2, Proxy, disabled public access and an approved private endpoint. Effective NSGs passed on all five VMs. Both compute probes timed out as expected. HN01 acquired a token and found seven empty catalogs. This verifies preflight only.

## Optional CA · PARTIAL (04f), FAIL (04g)

CA01 installed and passed CaCheck. The CaIssue guest stopped at Confirm-IssueLeaf in Issuance.ps1. The combined condition does not identify which leaf property failed. No second approval, trust distribution, revocation test or v3 rotation. The self-signed HPC workflow uses its own journal.

## Certificate staging recovery (04e)

The first Stage failure surfaced at the guest dispatch call. In the private runtime, numeric stack lines and the base exception identified GetRSAPrivateKey (0x80090014). Adding the Microsoft RSA and AES provider name to the encrypted PKCS#12 key bag moved the failure to the temporary UserKeySet import (0x80070002). The controller rewrapped the same v1 key and verified the original certificate thumbprint. MachineKeySet without PersistKeySet allowed the temporary exportable copy to be opened under RunAs. The guest disposes it after copying to the non-exportable machine CSP. The original profile, key type and SYSTEM/Administrators ACL checks passed on HN01. No installer ran during either failed retry.

The provider attribute and machine import changes are in the checkout with a regression test for the key bag. The controller suite passed, skipping Windows crypt32, the Windows PowerShell bridge and the standalone full media fixture. Source, workspace and local verification tests passed after adding the dedicated Terraform binary to PATH for the workspace test. Simulated jobs are excluded from live results.

## Installation and first jobs · PASS (06–09)

Each guest ran the full installer once. The ZIP digest, executable digest and required Microsoft signatures passed. All three setup receipts showed code 0. Health confirmed 6.3.8364.0, the expected roles, services, validation level 2 and firewall. The head verified all seven persisted connections and table probes. Both computes still timed out on direct SQL. The checks cover managed identity probes and persisted configuration. A separate service-level SQL identity audit remains open.

Two failures occurred after setup.

1. The first Get-HpcNetworkTopology call on a fresh head threw “Network topology has not been set.” The controller now handles this exact English response and propagates other errors. Enterprise configuration succeeded on resume. HN01 was offline with role None, credential reuse disabled and the job account in the User role.
2. Both Unknown computes advertised correct FQDNs with blank management IP and domain fields. Join timed out before assignment. With no management IP the controller now requires the scheduler FQDN and exactly one DNS A record matching Terraform. It also recognizes the exact AD computer DN. A private continuation checked the existing journal, setup and binding evidence and resumed the last Join and Job steps under the controller lock. Both computes reached Online and OK. The continuation used the normal job validation and phase transition. The complete sequence has not been repeated from scratch.

### Live scheduler evidence

Times are UTC when the controller recorded each pair. The task ran hostname.exe followed by whoami.exe.

| UTC | Phase | ID | Requested | Allocated | Hostname | Process identity | State | Exit |
|---|---|---:|---|---|---|---|---|---:|
| 11:45:47 | Install v1 | 1 | CN01 | CN01 | CN01 | `hpclab\hpcjob` | Finished | 0 |
| 11:45:47 | Install v1 | 2 | CN02 | CN02 | CN02 | `hpclab\hpcjob` | Finished | 0 |
| 12:11:18 | Rotate v2 | 3 | CN01 | CN01 | CN01 | `hpclab\hpcjob` | Finished | 0 |
| 12:11:18 | Rotate v2 | 4 | CN02 | CN02 | CN02 | `hpclab\hpcjob` | Finished | 0 |
| 12:21:52 | Test v2 | 5 | CN01 | CN01 | CN01 | `hpclab\hpcjob` | Finished | 0 |
| 12:21:52 | Test v2 | 6 | CN02 | CN02 | CN02 | `hpclab\hpcjob` | Finished | 0 |

## Rotation and independent verification · PASS (10)

The original cluster drained before changing bindings in the order CN01, CN02, HN01. The controller staged a new key and certificate. All three guests and the HPC cluster registry agreed on the active thumbprint after reboot. Each guest passed local store, private key, ACL and registry checks. The independent Test reopened phase v2, checked the sealed directory, repeated all three health and binding checks, verified seven persisted database mappings and ran jobs 5 and 6.

| Generation | Certificate thumbprint |
|---|---|
| v1 | `E186FE0D2EC237B5D2E0869CF73EAD77505E08EC` |
| v2 | `8BFF2FF291DC1D2909D1CADE9D9238985A97B3E2` |

| Node | Boot ticks at switch | Boot ticks after restart | Confirmed UTC |
|---|---:|---:|---|
| CN01 | 639333569920286380 | 639333644257639300 | 11:55:38 |
| CN02 | 639333573955000000 | 639333646085000000 | 11:58:36 |
| HN01 | 639333566878662800 | 639333648078187600 | 12:01:50 |

V1 stayed available until teardown for recovery. Rollback, retirement, stale peer rejection, CA rotation and the post-retirement All action were outside this proof (11–13).

## Full cluster operation

At 12:03:34 UTC, Azure reported all five VMs running with provisioning state Succeeded. HN01 passed the head health check at 12:03:05 after its reboot. This requires HpcScheduler and HpcManagement to be Running. Both computes passed the HpcNodeManager check. HN01 accepted submissions and returned allocations and task outputs for both computes. The head's scheduling state Offline excludes it from running user tasks. This keeps those tasks away from the head's SQL access. No user job targeted HN01.

## Automatic scheduling and calculations · PASS

The additional `Workloads` action ran on v2 after Test. For jobs 7–9 the head read both service states directly and confirmed both computes Online with health OK each time. [Cluster snapshots](cluster.json) record those readings. HN01's secondary role was None. The head remained the scheduler for every job.

Job 7 requested one node. Jobs 8 and 9 requested two nodes with a single node per task. No job in this group named a target host or required a specific node. Job 8 contained eight separate tasks. Job 9 used one native parametric sweep with inputs 1 through 32 and increment 1. The controller validated each task's allocation against hostname, whoami against the job account, Finished state, exit 0 and the square of every input. An independent journal check confirmed complete input sets without duplicates, including 32² = 1024. The observed even distribution is specific to this run.

[Task results](jobs.csv) use the controller receipt time for each job or pair. Blank requested nodes indicate automatic placement. For the extended jobs, node and account fields represent the values checked by the guest. The parent of the sweep is excluded from the task count. The six pinned jobs checked hostname and process identity only.

To repeat all five scenarios in a fresh lab, follow [Run 06](../../Run06.md) through Install, Rotate and Test, then run `"$HOME/.local/state/hpc-azure-lab/tools/run-hpc-lab" -Action Workloads` before teardown. The extended jobs have been tested live on v2 only.

## Cleanup · PASS (14)

Destroy started at 12:26:01 UTC, 2m01s after the suggested start to complete the extra scheduler tests. It finished at 12:29:04 UTC, 3h44m54s after Apply began. Terraform destroyed 44 resources and retained zero managed instances. Both command journals were clear. After a fresh certificate login, independent ARM and VM inventories both returned zero. Check passed with zero lab resources and confirmed probe group access denial. The operator-owned resource group and access identity remain. This inventory does not verify the final bill.

## Reproducibility

The final local controller suite produced 24 PASS lines. The three fixture skips are listed above. Source integrity, workspace and simulated local verification passed with the updated manifest. The privileged Windows operations were exercised on the Azure lab. The checkout includes the Workloads action, the three live recovery fixes and regression tests. The private diagnostic changes and the one-time continuation are excluded. Both AD PKI audits returned zero publications. No CA profile exception was made.
