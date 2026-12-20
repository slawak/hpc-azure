# Run 05 · Sweden Central · 20 December 2026

**PARTIAL.** Domain passed. CaTest verified SQL and the workgroup CA but rejected the signed probe certificate. The independent revocation diagnostic succeeded. HPC installation and the lifecycle stayed blocked. [Sanitized timeline](console.txt) · [Acceptance criteria](../../Abnahme.md) · [Run 04](../20261219-04/README.md)

The directory uses the start date in Europe/Berlin (00:26 CET). The initial Check began on 19 December at 23:26:51 UTC. Apply started at 23:28:08 UTC. Destroy finished on 20 December at 00:50:22 UTC, **1h22m14s after Apply started**. Final independent verification finished at 00:50:42 UTC.

## Starting point and deployment

The operator supplied branch `codex/local-lab-run-05` and revision `7ba712b`. Git could not read the linked worktree metadata inside the sandbox. Branch and revision therefore rely on the handoff. Initial Git cleanliness could not be verified. All 26 deployment files matched the reviewed manifest. A separate private file digest inventory captured the starting workspace.

PowerShell 7.7.1, Azure CLI 2.85.0, Terraform 1.17.3, AzureRM 5.16.0 and Random 3.9.1 ran through the dedicated environment. One initialization and one saved-plan apply used the private provider mirror, state and certificate identity. The reviewed plan contained 34 AzureRM creations and 10 local password resources, with no updates, replacements, deletions, group creation or unrelated resources. Apply completed in 4m45s without import or reconciliation. The launcher rejected an offline TestProviders invocation that inherited a Terraform setting from the formatting check. Running it in a clean shell passed all five tests.

All five private Standard_D4s_v5 VMs in rg-hpc-test-05 ran Windows Server 2025 Datacenter Gen2 image 26100.34034.261209. DC01 (.4) hosts AD DS and DNS. CA01 (.5) uses Azure DNS and remains in a workgroup. HN01 (.10), CN01 (.11) and CN02 (.12) use DC01 alone for DNS on 10.77.0.0/24. Only HN01 had a system-assigned identity. No NIC public IPs or VNet peers were present. The single public IP belonged to NAT. The SQL endpoint was 10.77.1.10.

## Acceptance

| Item | Result | Live evidence and limits |
|---|---|---|
| 01 | PARTIAL | Dedicated state, assigned group and lease, zero initial resources, probe denial and isolated network verified. Budget, quota preparation and billing remain operator checks. |
| 02 | PASS | Formatting, init, validation, five provider tests and reviewed plan passed. |
| 03 | PASS | Five private VMs, approved endpoint, SQL Ready, assigned administrator object and tenant matched, Entra-only, TLS 1.2, Proxy and public network access disabled. Seven HPC databases online plus system master. |
| 04, 04a–04d | PASS | Domain took 33m23s. DC01 promotion and reboot, directory services, DNS, three member boot changes and elevated setup checks passed. Exactly HN01, CN01 and CN02 in the HPC OU. Secure channels and Kerberos audited. Join delegation removed, join account disabled, quota zero, setup and job accounts enabled. |
| 04e | PARTIAL | Private CA key operations stayed on CA01. DC01 had no matching private root and each member installed only the public root. The probe contained six expected SANs. No HPC generation or PFX was deployed. |
| 04f | PASS | CA01 standalone server role 2, outside AD, no managed identity. Standalone RSA-3072 SHA-256 root, role and policy checks, service restart, identical certificate on readback. DC01 reported zero PKI publications before and after setup and CRL distribution. |
| 04g | FAIL | One pending submission and controlled approval. The signed leaf failed the fixed profile. Separate diagnostics verified three valid Windows chains followed by three explicit revocations. No probe PFX. |
| 05 | PASS | All five effective subnet NSGs verified. Both computes timed out on 1433. HN01 resolved only the private IP, obtained an IMDS SQL token and used the assigned administrator token with TLS certificate validation to check seven empty catalogs. |
| 06–08 | NOT RUN | No HPC Pack 2019 Update 3 media, installation, service versions, service identity SQL sessions, grants, database mappings, cluster roles or job account proof. |
| 09–13 including 12a | NOT RUN | No live jobs, rotation, rollback, v1 retirement or final rerun. Journal remained in domain with probe started. |
| 14 | PASS | Destroy removed 44 instances in 3m04s. Check and a fresh certificate login confirmed the boundary and empty group. ARM resources, Terraform instances and pending commands all zero. Billing reconciliation remains with the operator. |

| Requested job checkpoint | CN01 | CN02 |
|---|---|---|
| Initial v1 | NOT RUN | NOT RUN |
| First v2 | NOT RUN | NOT RUN |
| Rollback v1 | NOT RUN | NOT RUN |
| Second v2 | NOT RUN | NOT RUN |
| Before and after retirement | NOT RUN | NOT RUN |
| Final v2 Test | NOT RUN | NOT RUN |
| All in done | NOT RUN | NOT RUN |

No live job IDs or process identities exist. The offline workflow uses simulated jobs.

## Findings and recovery

**Effective NSGs.** Run 04 lacked permission. This time the live read succeeded. The CLI returned two entries for DC01, the assigned subnet NSG and a Network Manager DefaultIPv6OutboundDeny. It also represented wildcards with both address families. The old verifier demanded exactly one entry. The [updated verifier](../../../agent/access/LocalHpc.Verification.ps1) checks the additional deny separately, requires the assigned scope and IPv6 host destinations, normalizes dual-stack wildcard pairs and compares priorities numerically. It still checks every expected custom subnet rule and rejects additional allows. Simulated negative tests, captured-response replay and live reads on all five NICs passed. No Azure rule changed.

**Certificate profile.** Unlike Run 04, CA setup succeeded on the fifth VM without any DC workaround. The second CaTest reached CaIssue. Line 446 in the assembled guest source maps to Confirm-IssueLeaf in [Issuance.ps1](../../../src/guest/Issuance.ps1). The CA receipt remained pending while the database already held an issued certificate for request 2. Read-only inspection verified the original CSR hash, matching public key, issuer, CA pin, subject CN=HN01 and absence of a private key in the response. The CSR requested critical Basic Constraints with CA=false. The issued DER omitted OID 2.5.29.19. Independently, AD CS emitted a CDP beginning with `file://C:/` where the exact profile requires `file:///C:/`. Both controller checks rejected the actual DER. The observed policy EditFlags were 0x146. Which Windows policy behavior produced each difference remains unresolved.

The signed record could not be corrected by retrieving it again. A new approval would violate this run's single-probe procedure. No duplicate request, journal reset, partial CA adoption or profile exception was used. The controller never accepted the leaf. The separate diagnostic measured Windows trust without deploying the leaf or advancing the journal. Using the pinned public root, each member verified the signed CRL and direct offline chain. After matching the CA receipt, original controller CSR digest, Request.RawRequest, key and exact RawCertificate, the diagnostic revoked only this rejected serial on CA01 with reason 4 (superseded). CRL 3 contained that single serial. All three member hashes matched the published CRL, and Windows returned only Revoked. These results establish revocation behavior while leaving 04g failed.

## Next run

Reproduce the Windows Server 2025 standalone CA output in an isolated fixture first. Inspect the pending extensions and policy processing, then prove the signed DER includes explicit end-entity Basic Constraints and the exact local CDP. Check both errors independently before another paid deployment. Retain one approval per request, require unchanged CA and request bindings and keep the negative profile tests. Rerun CaTest before granting SQL access or installing HPC. Plan separate time for installation and all live job checkpoints.

The PowerShell suite passed including issuance and CDP regressions. Offline skips were the full ZIP, Windows crypt32 tests and the Windows PowerShell CSP/PFX bridge. Raw evidence, controller files and Terraform artifacts stayed private. The runner loads the verifier directly from the agent checkout. No manifest-bound runtime source changed.
