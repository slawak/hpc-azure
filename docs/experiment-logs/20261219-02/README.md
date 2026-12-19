# Local Codex HPC provisioning access verification

On 2026-12-19, the WSL setup reached `Active` and passed a live operator `Audit` and sandbox `Check`. The certificate-backed service principal could list its own lab group, which contained zero lab resources. Azure returned the expected authorization denial for `rg-hpc-test`, the separate group retained from [run 01](../20261219-01/README.md).

The [verification log](console.txt) combines sanitized excerpts from the operator transcript, captured tool output, and a final read-only verification. UTC timestamps appear where they were captured. Azure IDs, generated lab names, and the WSL username are replaced with placeholders.

## What ran

The operator used the Visual Studio Professional subscription in Azure Public Cloud. The lab was prepared in `westeurope` with `Standard_D4s_v5` selected and a 360-minute certificate window. The environment used Codex 0.179.0, PowerShell 7.7.1, Azure CLI 2.85.0, and the installed Snap Terraform 1.17.3. Terraform used AzureRM 5.16.0 and Random 3.9.1 from the signed downloads in the local mirror. The verified implementation was commit `1757d20`.

| Step | Evidence |
|---|---|
| Workspace and tools | The operator generated `hpc-lab` for the separate agent worktree. The signed provider mirror populated successfully. `Probe` found Terraform 1.17.3 and could bind a private Unix socket. |
| Sandbox isolation | The operator directory appeared as a mode-`000` mount point and was inaccessible. The host Azure profile was unreadable inside the sandbox. The launcher refused to run from the regular terminal. |
| Terraform tests | All four mocked cases passed using the locked providers and an empty temporary Azure CLI cache. |
| Azure preflight | West Europe reported 0 of 20 regional vCPUs used and 0 of 20 DSv5-family vCPUs used. The live catalog confirmed 72 operations and 39 policy aliases. The policy test also passed 84 local fixtures. |
| Azure preparation | The initial record entered `Granting` at 15:18:19 UTC. After correcting Entra readback, `Prepare` resumed that record and wrote the agent handoff in phase `Active` at 15:22:01 UTC. |
| Live verification | The operator identity, group-scoped role, deny policy, and Entra identity passed `Audit`. The sandbox signed in with the lab service principal, was denied access to `rg-hpc-test`, and reported **0** lab resources. The read-only recheck completed at 15:26:29 UTC. |

## Fixes during the run

1. The original guard checked whether the operator directory path existed. Bubblewrap leaves a path visible for a denied directory. The [runner](../../../agent/access/Invoke-LocalHpcLab.ps1) now tests whether the directory can be opened.
2. `az version` populated the lab CLI cache with housekeeping files. Preparation stopped before creating an operator record. The unsigned cache had zero cached subscriptions and was archived locally. `Probe` now uses a disposable cache, and the provisioning cache remained empty during the repeated probe.
3. Entra returned the credential identifier as a hex thumbprint. A read-only Microsoft Graph lookup confirmed a single certificate credential, zero passwords, an exact public-certificate match, and the expected expiry. The [initializer](../../../agent/examples/Initialize-LocalAzureLab.ps1) now verifies the certificate bytes, type, usage, and expiry. The successful retry reused the saved lab and service principal.

## State at verification

- The operator record and agent manifest were present, and the lab was `Active`.
- The existing lab group remained empty and assigned to the dedicated provisioning service principal. Its certificate was valid until **2026-12-19 21:18:19 UTC**.
- Terraform deployment, AD DS and AD CS setup, HPC job and rotation tests, and teardown remain open. The next step is to start `Full` in the agent checkout after choosing `hpc-lab`. [Corrected local sequence](../../../agent/LocalCodex.md) · [Azure acceptance checks](../../Abnahme.md)
