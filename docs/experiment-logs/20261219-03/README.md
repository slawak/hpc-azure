# Azure HPC lab acceptance run

**Finished at 17:19:54 UTC (18:19:54 CET).** Active Directory passed. AD CS failed the no-publication criterion. Azure denied SQL provisioning in West Europe again, so the live HPC lifecycle remains open. Cleanup left zero deployed resources and retained the assigned resource group and service principal. [Sanitized console output](console.txt) · [Acceptance criteria](../../Abnahme.md)

The run started on 2026-12-19 at 15:57:02 UTC in the assigned West Europe group with `Standard_D4s_v5`. Azure reported Windows Server 2025 Datacenter Gen2 image `26100.34034.261209` on all four VMs. The local tools were PowerShell 7.7.1, Azure CLI 2.85.0, Terraform 1.17.3, AzureRM 5.16.0, and Random 3.9.1. The linked Git metadata was unavailable here. Run 02 recorded commit `1757d20`. The 26 reviewed runtime checksums passed after the fixes in this run. [Run 02](../20261219-02/README.md)

## Acceptance results

| Criteria | Result | Evidence |
|---|---|---|
| 01 | Partial | The assigned identity could read its own group and received the expected denial on the boundary probe. The state stayed separate. Azure confirmed the image, four deployed VMs, and no VNet peers. Run 02 covers quota preflight. Budget and billing were outside this role's checks. |
| 02 | Passed after fixes | Terraform formatting, initialization, validation, all four provider mock tests, and scoped plan reviews passed. The first plan failed the client ID check before deployment. |
| 03 | Partial | Four private VMs, ready agents, one public IP attached to NAT, and both subnet NSG associations were verified. SQL creation was denied. Seven empty databases, SQL public-access readback, and the approved Private Endpoint remain open. |
| 04, 04a–04d | AD passed | DC01 was the sole PDC. AD DS services, SYSVOL, NETLOGON, the F: paths, three OU members, DNS records and forwarder, new boots, secure channels, and the elevated x64 setup context passed. The join account was disabled, its delegation removed, and the machine-account quota was zero. Successful setup-account Kerberos events from the three member IPs numbered 10 on HN01 and 4 each on CN01 and CN02. SQL DNS and the HPC setup context remain open. |
| 04e–04f | Partial, AD CS failed | DC01 had only `ADCS-Cert-Authority` installed and one standalone RSA 3072/SHA-256 root with its private key. The lab root appeared in Enrollment Services, Certification Authorities, and AIA. A CDP object contained a CRL. CertSvc was stopped, the controller had no CA pin, and the no-AD-publication criterion failed. |
| 04g | Open | No probe request, approval, member chain validation, revocation test, or probe PFX. The CA publication finding stopped the acceptance run before issuance. |
| 05–08 | Open | The deployed NSGs and their subnet associations were checked. Effective NSG output, SQL traffic and identity, media signatures, installer and file versions, database mappings and audit, and live job privileges remain open. |
| 09–13, including 12a | Open | Live HPC setup, jobs, certificate rotation, rollback, v1 retirement and revocation, and the `All` rerun require the full lab. The local controller suite passed with simulated HPC cmdlets and jobs. The full media ZIP check was skipped. |
| 14 | Passed for cleanup | Terraform destroyed 32 managed instances. `Check` returned zero lab resources. A fresh certificate sign-in matched the assigned principal and read the original group's lease tags. ARM returned zero total inventory entries. Terraform had zero managed instances and the controller had no pending commands. Billing reconciliation remains open. |

## Failures, fixes, and retries

- **15:57–16:04 UTC.** `Full` initially rejected the client ID reported through Azure CLI authentication. The runner now authenticates AzureRM with the same assigned principal's certificate and still checks both IDs. A second `Full` reached Apply before a blocked telemetry call ended the process. I disabled Azure CLI telemetry, reconciled the inventory with state, removed the single detached head NIC that Azure had created outside state, and resumed with a reviewed plan.
- **16:04–16:10 UTC.** Azure rejected an `Allow` rule using `AzurePlatformLKM` and denied SQL server creation with `ProvisioningDisabled`. I scoped activation to Microsoft's two public-cloud KMS IPs. The private directory-only retry initially failed validation because the copied NSG referenced a managed resource group. I corrected that copy to use the assigned group data source. Apply then passed. The private variant deferred SQL creation and only its AD DNS assertion. [KMS endpoint documentation](https://learn.microsoft.com/en-us/troubleshoot/azure/virtual-machines/windows/windows-vm-activation-error-0xc004f074)
- **16:18–16:55 UTC.** DC01 promoted and rebooted. The OU delegation failed on a PowerShell ADSI property assignment. Using the underlying `DirectoryEntry` members fixed it. An elevated Run Command then bound a positional value to the optional envelope despite receiving no protected parameters. The generated script now binds an envelope only when the controller sends one. The member checks passed after retry. The local controller also skips its optional Graph lookup because the sandbox permits the Azure management and sign-in endpoints. Guest IMDS remains the identity source for that path.
- **16:58–17:13 UTC.** A repeat `DomainCheck` with extra diagnostics returned malformed Base64 and interrupted `CaTest`. The standard checks passed on retry. `CaInstall` then rejected the active exit module because the registry provider wrapped the multi-string in another array. The reviewed fix reads the typed registry value and requires one default Microsoft module. The read-only audit independently confirmed the four AD publications, which triggered the acceptance stop condition. The CA was left stopped and the directory objects were left for teardown. Kerberos proof came from DC01 event IDs 4768 and 4769. [Kerberos event documentation](https://learn.microsoft.com/en-us/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/event-4768) · [Service-ticket event documentation](https://learn.microsoft.com/en-us/windows/security/threat-protection/auditing/event-4769)
- **17:14–17:15 UTC.** I restored the full Terraform inputs and reviewed a plan with exactly the nine SQL-related creates. Azure again returned `ProvisioningDisabled`. This subscription needs Azure SQL access in West Europe, or a separately approved lab allocation in an eligible region, before HPC acceptance can continue. [Azure SQL regional access](https://learn.microsoft.com/en-us/azure/azure-sql/capacity-errors-troubleshoot)
- **17:16–17:19 UTC.** `Destroy`, `Check`, and the independent empty-inventory and identity verification all exited 0, before the 19:15 CET cutoff.

## Analysis

- **AD provides a tested starting point.** Promotion, delegation, member joins, and elevated checks completed after the fixes. DC01's Kerberos audit corroborated the member checks. The directory-only run leaves private SQL DNS and the HPC installer context to be verified in the full lab.
- **CA initialization and AD publication are separate failures.** The registry read rejected a valid Microsoft exit module. The typed-read fix passed local tests. The DC audit independently confirmed that the installed root and CRL had already reached the lab directory. A fresh run needs to demonstrate that the installation path meets criterion 04f before a probe is submitted. The audit established the affected containers and left the exact publication step unresolved.
- **SQL is an independent Azure prerequisite.** The final plan contained only SQL-related creates, and Azure returned the same regional restriction at logical server creation. The next SQL test should establish that the assigned subscription can create the intended server in an approved region before provisioning another four-VM lab.

## Azure SQL access check

**2026-12-19, 17:49–17:54 UTC, read-only.** The active Azure CLI subscription matched the lab handoff. The Visual Studio Professional subscription was enabled and `az provider show` reported `Microsoft.Sql` registered with West Europe in its server catalog. The [subscription-specific SQL capabilities API](https://learn.microsoft.com/en-us/rest/api/sql/capabilities/list-by-location?view=rest-sql-2025-01-01) returned a regional provisioning restriction for West Europe. Both API versions `2023-08-01` and `2025-01-01` agreed.

| Region | Region status | Logical server 12.0 | Standard S0 / S1 / S3 | Result |
|---|---|---|---|---|
| `westeurope` | Visible | Visible | Visible / Visible / Visible | Restricted |
| `northeurope` | Visible | Visible | Visible / Visible / Visible | Restricted |
| `germanywestcentral` | Visible | Visible | Visible / Visible / Visible | Restricted |
| `swedencentral` | Available | Default | Default / Available / Available | Candidate |
| `francecentral` | Available | Default | Default / Available / Available | Candidate |

Azure explicitly reported that provisioning was restricted in the three regions marked `Visible`. This matches the [16:04:11 failure and 17:15:20 SQL-only retry](console.txt). The logical server failed before database creation or Private Endpoint approval. Changing DTU tiers or enabling public access would leave the regional restriction in place. The response did not explain whether the underlying constraint was temporary capacity or subscription eligibility.

**Keep version `12.0`.** [HPC Pack 2019 Update 3](https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps) supports Azure SQL Database without prescribing a logical server version. Azure returned only `12.0` in all five regions. [Azure SQL and standalone SQL Server use different version numbers](https://learn.microsoft.com/en-us/sql/relational-databases/performance/cardinality-estimation-sql-server?view=azuresqldb-current#database-compatibility-level).

Both candidates listed locally redundant SQL backups and the run 03 Gen2 Windows image `26100.34034.261209`. The Compute SKU API returned no restrictions on `Standard_D4s_v5` in either region. Each reported 0 of 20 regional vCPUs and 0 of 20 DSv5 vCPUs used. The four lab VMs need 16. These checks do not reserve capacity.

**Evidence limits.** Activity Log queries returned no matching records and the SQL usage query returned no metrics. The current principal could not read the retained group's inventory. The cleanup result above comes from the original run. No Azure resource was created, modified or deleted during this follow-up. Owner approval, a live server test and its teardown remain pending.

### Subscription owner decision

- **Keep West Europe.** Request [SQL Database region access](https://learn.microsoft.com/en-us/azure/azure-sql/database/quota-increase-request?view=azuresql) under *Service and subscription limits (quotas)*. Include `ProvisioningDisabled`, both UTC timestamps and the [lab sizing](../../../infra/sql.tf) of one server and seven databases totaling 190 DTUs (3 × S0, 3 × S1, 1 × S3).
- **Move the lab.** Approve a fresh allocation in Sweden Central or France Central. The existing group and [policy](../../../agent/access/Guard.rules.json) are tied to the assigned region.

## Suggested next steps

1. **Confirm Azure SQL access.** Repeat the [read-only preflight](../../../agent/LocalCodex.md) in the approved region. Once authorized, test only the logical server with Entra-only authentication, TLS 1.2, Proxy and public access disabled. Verify the settings, remove the test server and confirm the inventory returns to baseline. Record the region, UTC time, result and cleanup before the full run.
2. **Isolate the CA installation in a fresh lab.** Capture the AD PKI inventory before setup and after each installation stage to identify where publication starts. Verify the corrected registry read, an empty publication query, and the same CA pin on a repeat check. Confirm the probe request starts pending and is approved exactly once. Verify valid chains on all three members, then a higher CRL number and an explicit revoked result on each member. [Acceptance criteria 04f–04g](../../Abnahme.md#nur-bei-ad-cs-ausfüllen)
3. **Run full HPC acceptance once both prerequisites pass.** Capture the exact checkout commit and image version. Verify private SQL DNS, the Private Endpoint, effective NSG rules, and managed-identity activity in SQL audit. Then run the media and setup checks, jobs on both compute nodes, rotation, rollback, v1 retirement and revocation, and the `All` rerun in phase `done`. [Azure acceptance checklist](../../Abnahme.md)
4. **Close out the next run.** Reserve time for `Destroy`, repeat the fresh sign-in and zero-resource inventory checks, and have the subscription owner reconcile billing for the run. Keep the raw logs and Terraform state in the private work area.
