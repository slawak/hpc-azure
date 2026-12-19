# Run 04 · Sweden Central · 19 December 2026

**Private SQL access and Active Directory passed. CA setup failed while trying to publish root trust in AD.** No certificate was issued to the probe or HPC nodes. The controller stopped before HPC installation. [Sanitized console and timestamps](console.txt) · [Acceptance checklist](../../Abnahme.md) · [Run 05 approval questions](#run-05-approval-questions) · [Run 03 handoff](../20261219-03/README.md#suggested-next-steps)

The run lasted from 18:15 to 19:31 UTC (19:15–20:31 CET). **Cleanup passed with zero resources remaining in the assigned group.** The assigned group was in Sweden Central. Azure reported Windows Server 2025 Datacenter Gen2 image `26100.34034.261209` on all four `Standard_D4s_v5` VMs. The local tools were PowerShell 7.7.1, Azure CLI 2.85.0, Terraform 1.17.3, AzureRM 5.16.0 and Random 3.9.1. The linked Git worktree metadata was inaccessible, so the exact checkout commit is unknown.

## What passed

| Criteria | Result | Evidence |
|---|---|---|
| 01 | Partial | Empty group, assigned identity, scoped read and expected denial on the boundary group. No VNet peers. Billing and budget remain owner checks. |
| 02 | Passed after recovery | Formatting, initialization, validation and four provider tests passed. Reviewed recovery plans imported three existing resources. |
| 03 | Passed | Four private VMs, a single NAT public IP, an approved Private Endpoint, disabled SQL public access and seven online databases. The head node verified all seven were empty. |
| 04–04d | Passed | DC01 promoted and rebooted. HN01, CN01 and CN02 joined, rebooted and passed secure-channel, DNS and elevated setup-account checks. Directory sealing and verification passed with quota zero. DC01 recorded successful Kerberos events 4768 or 4769 for the setup account from HN01 (16), CN01 (8) and CN02 (8). |
| 04e–04f | Incomplete, CA failed | Only the intended CA role was installed. Setup left a local CA certificate, an incomplete receipt, a stopped service and no controller pin. The last AD inventory was empty. No HPC private key was deployed. |
| 04g | Blocked | No probe request, approval, member chain verification, CRL increment, revocation test or probe PFX. |
| 05 | Partial | HN01 verified SQL TLS and obtained an IMDS SQL token. TCP 1433 timed out on both compute nodes. The two deployed NSGs each had one subnet association. Effective NSG queries were denied on every NIC. |
| 06–08 | Open | No media verification, installer, live HPC grants, service audit, database mapping or job-account proof. |
| 09–13 including 12a | Open | Live jobs, rotation, rollback, v1 retirement and revocation, and the final `All` rerun require a working CA for this run. The local workflow tests used simulated jobs. |
| 14 | Passed | Destroy removed 41 Terraform instances. Check and an independent fresh certificate sign-in confirmed zero ARM resources, zero managed instances and no pending command. The original group, lease and principal remain available. Billing reconciliation is open. |

The final local PowerShell suite passed, including the simulated lifecycle and wrapped-response regression. The full media ZIP check was skipped. All 26 checkout files matched the updated manifest.

## SQL and deployment recovery

The standalone SQL probe first failed the policy check because I used the application ID. Using the assigned principal's object ID succeeded. Independent reads returned Ready, Entra-only authentication, TLS 1.2, Proxy and public access disabled. The probe was deleted and the group returned to zero resources before `~/.local/state/hpc-azure-lab/tools/run-hpc-lab -Action Full`.

The sandbox interrupted `Full` during apply on a blocked telemetry request. I disabled telemetry in the shell and private CLI configuration and resumed with individual runner actions. The [launcher generator](../../../agent/examples/Initialize-LocalCodexSandbox.ps1) now opts out before PowerShell starts. I reconciled the HN01 NIC and private DNS link with Terraform. The subnet NAT association was absent and needed creation. The interrupted SQL request was still running during the first recovery apply. After Azure completed it, I verified the administrator and server settings before importing the server. Azure denied polling the Proxy update on both the probe and lab server. Direct reads confirmed Proxy on each. The final plan imported the server and created seven databases and the endpoint.

After the CA stop, I ran the controller's SQL diagnostics in a private copy with writes removed. Both compute nodes timed out as expected. HN01's transport response wrapped after the first 256 characters. The old decoder read only the first 245 Base64 characters following the prefix. [The controller](../../../src/Azure.ps1) now reads consecutive Base64 lines and still checks the node and action. The [regression test](../../../tests/Azure.Tests.ps1) and live retry passed. HN01 resolved only `10.77.1.10`, obtained a managed-identity token and connected with certificate validation enabled using the assigned administrator's token. All seven catalog guards passed. No database grants were made. HPC service access remains untested.

## Where the CA installation failed

1. The AD publication query was empty before and after the Windows feature installation. The deployment cmdlet rejected a temporary, unprivileged [AD DS credential](https://learn.microsoft.com/en-us/powershell/module/adcsdeployment/install-adcscertificationauthority?view=windowsserver2025-ps#-credential) with access denied. A read-only audit verified that the account was removed, no CA was configured, no matching certificate existed and CertSvc was stopped.
2. On the same empty role I retried as SYSTEM. I temporarily denied direct child creation by SYSTEM and DC01's machine account in Enrollment Services, Certification Authorities, AIA and CDP. The installer created the local certificate, attempted to create directory root trust and failed at `Publish CA in DS` and `Set Security`. The original permissions were restored and checked. A second audit found zero remaining temporary denies and zero publications.
3. The second attempt left a partial CA. I kept it stopped and did not adopt its certificate or complete the receipt. The two experimental workarounds were discarded. [Authority.ps1](../../../src/guest/Authority.ps1) retains stage checks and stops CertSvc on an initialization failure. [Guest error reporting](../../../src/guest/Main.ps1) exposes only an allowlisted publication stage and count alongside the existing error metadata.

The failure happened inside Windows setup, before the controller applied exit-module flags and local CRL paths. Those later settings cannot prevent this initial publication. Microsoft also describes [directory configuration for domain-member standalone CAs](https://learn.microsoft.com/en-us/windows-server/identity/ad-cs/migrate-certification-authority). An empty publication query after failed setup does not satisfy 04f.

## Next run

**Recommendation.** Keep Sweden Central and test a standalone workgroup CA on a fifth private VM, `CA01`. Keep the requirement that AD contain no CA publication. Use Run 05 to prove SQL and certificate issuance, trust and revocation before spending time on HPC. Run 04 took 76 minutes to reach cleanup without installing HPC.

### Run 05 approval questions

**Approved on 19 December 2026 — 1A, 2 both, 3B, 4B.** Use CA01, both group-scoped permissions and one paid Sweden Central deployment. Proceed to HPC only after SQL and CA pass and time permits. **Window updated on 20 December 2026.** Plan for four hours (240 minutes) from the start of deployment, including about 20 minutes for cleanup. Timing is operator-managed. The operator handoff is pending. No new deployment has started.

1. **May we move AD CS from DC01 to a fifth VM named CA01 and update the acceptance criteria?**  
   **A (approved)** — Use one additional Windows Server 2025 `Standard_D4s_v5` VM in Sweden Central. This raises the total from 16 to 20 vCPUs and adds VM and disk costs. CA01 stays outside the domain, with no public IP, no SQL access and no direct enrollment traffic from members. The controller relays certificate requests, public certificates and CRLs through Azure Run Command. The CA private key stays on CA01. DC01 continues to host AD DS and DNS.  
   **B** — Keep four VMs and the CA on DC01. Retain the publication prohibition. Limit follow-up to research and local tests until there is a supported way to prevent publication during setup. Do not repeat either failed workaround.

2. **Which permissions may the subscription owner add to the lab role?** Choose either, both or neither. Keep the assignment limited to the lab group. The owner must verify the operation names and scope before applying changes.  
   **SQL** — `Microsoft.Sql/locations/connectionPoliciesAzureAsyncOperation/read` lets the runner check the Proxy update. Without it, verify Proxy by direct readback and reconcile Terraform if polling fails.  
   **NSG** — `Microsoft.Network/networkInterfaces/effectiveNetworkSecurityGroups/action` lets the runner inspect effective NIC rules. Without it, retain the subnet and TCP tests and mark the effective-rule check open.  
   **Approved** — Both permissions. Neither choice authorizes broader subscription access.

3. **How far may Run 05 proceed once both SQL and CA checks pass?**  
   **A** — Stop after the certificate revocation probe, destroy the lab and document the results. Schedule HPC separately.  
   **B (approved)** — Continue into HPC if time permits. This includes database grants to the head identity, installation, jobs on both compute nodes, rotation, rollback, a second rotation, v1 retirement and revocation, and the final `All` rerun. Stop before HPC if either prerequisite fails.

4. **Do you authorize a paid Azure run after the code and owner-side changes are ready?**  
   **A** — Local implementation and tests only. No Azure changes or spend.  
   **B (approved)** — Authorize one Sweden Central deployment within the updated four-hour window, including teardown and verification. The subscription owner checks cost and quota before launch and reconciles billing afterward.

### Local readiness

The five-VM configuration is implemented in the agent worktree. Terraform 1.17.3 validated the generated local configuration. All five provider mock tests and the local controller suite passed, including rejection of an unexpected AD publication, CA01 replacement and domain membership. Windows-specific and full media checks remain open. The separate VisualStudio50 plan test requires Terraform 1.11.4 and stopped on the version check. The remaining agent preflight and workspace suites passed separately. These are offline results. Run 04’s group returned zero deployed resources on the latest read-only check.

### Operator handoff for Run 05

Use a regular WSL PowerShell terminal with the subscription owner’s Azure login. The operator sets the guard policy, role, certificate lifetime and read-only handoff.

1. Stop the agent before changing its handoff. Verify that the operator checkout on `codex/local-lab-run-04` and the agent worktree on `codex/local-lab-run-05` use the same reviewed commit. With Run 04 in phase `Cleaned`, archive both private directories (`~/.local/state/hpc-azure-lab` and `~/.local/state/hpc-azure-lab-operator`) together under a mode-0700 directory before creating a fresh allocation. The initializer supports one active local record.
2. Follow [local sandbox setup](../../../agent/LocalCodex.md#1-werkzeuge-und-sandbox-vorbereiten) to recreate the launcher, private directories and provider mirror. Verify the five provider tests. In the test subscription, confirm the budget, SQL availability, 20 free regional vCPUs and 20 free DSv5 vCPUs, then run the operation and alias checks. Create `rg-hpc-test-probe` if needed and leave it empty. Reserve the unused name `rg-hpc-test-05` for `Prepare` to create and mark. [Azure preparation](../../../agent/LocalCodex.md#2-azure-vorbereiten-und-die-rechte-prüfen)
3. In the setup shell, use the following settings after defining `$azure`, `$agentRepo` and `$launcher` as in the guide. The 360-minute credential starts during setup and allows time for handoff before the four-hour deployment window. The sandbox initializer regenerates the launcher with telemetry disabled. It leaves the Azure handoff to `Prepare` and the private runtime to `Initialize` or `Full`.

```powershell
$settings = @{
    Prefix = 'hpcwsl05'
    Location = 'swedencentral'
    VmSize = 'Standard_D4s_v5'
    LifetimeMinutes = 360
    ResourceGroupName = 'rg-hpc-test-05'
    BoundaryResourceGroup = 'rg-hpc-test-probe'
    AcceptHpcLicense = $true
}
./agent/examples/Initialize-LocalAzureLab.ps1 @azure @settings -Action Prepare -WhatIf
$lab = ./agent/examples/Initialize-LocalAzureLab.ps1 @azure @settings -Action Prepare
if ($lab.Phase -cne 'Active' -or $lab.Group -cne $settings.ResourceGroupName) {
    throw 'Check the setup phase and deployment group.'
}
./agent/examples/Initialize-LocalAzureLab.ps1 @azure -ConfirmLab $lab.LabId -Action Audit
codex sandbox -C $agentRepo -P hpc-lab -- $launcher -Action Check
```

Confirm the boundary group exists and the HPC terms remain accepted before running the block. The local profile adds the CA01 allowlist entry and scopes the role assignment and policy to `rg-hpc-test-05`. Expect a successful audit, an explicit denial on `rg-hpc-test-probe` and zero deployed resources. Start the agent with the new handoff and enough lease time.

### Run 05 execution plan

1. **Verify the allocation.** Confirm the five-VM policy, both scoped permissions, quota, budget and credential lifetime. Check the boundary denial and empty inventory with `Check`. For individual actions, run `Initialize` once for the new handoff, then `Plan` and review the scoped changes. `Full` initializes a missing runtime automatically.
2. **Deploy and join.** Start the four-hour window at `Apply` (or launch of `Full`). Aim to begin cleanup around minute 220. The runner has no elapsed-time cutoff. Use individual actions to decide when to stop. After a successful apply, run `Domain`.
3. **Prove SQL and networking.** `CaTest` first reads back the server, connection policy and private endpoint. Require the assigned principal object ID, Entra-only authentication, TLS 1.2, Proxy, disabled public access and an approved private link. Verify effective subnet NSG rules on DC01, CA01, HN01, CN01 and CN02. The guest probes must confirm blocked TCP 1433 from both compute nodes and seven empty databases over TLS from HN01.
4. **Prove CA isolation and revocation.** The same `CaTest` then compares DC01’s AD PKI inventory before and after CA setup, restart and CRL publication on CA01. Require zero publications, an unchanged pin on repeat, one pending request and one approval. Require all three members to report a valid chain, then a higher CRL number and explicit revocation. Stop on any failure. Never adopt a partial CA.
5. **Exercise HPC if prerequisites pass and time permits.** Run `Install → Test → Rotate → Test → Rollback → Test → Rotate → Test → Retire → Test → All`. The final `All` requires phase `done` and repeats the checks and both jobs.
6. **Clean up on every outcome.** Run `Destroy` and `Check` even after a failure. `Full` attempts its own teardown. Repeat the fresh sign-in and empty ARM inventory checks, verify zero managed instances and pending commands, and save sanitized evidence under the new run’s dated log directory. Preserve the group and principal.
