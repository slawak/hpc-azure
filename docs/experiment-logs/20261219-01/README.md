# Local Codex Azure Reader experiment

The Reader setup for `rg-hpc-test` succeeded on 2026-12-19. Codex signed in with the certificate-backed service principal and read the empty group in `westeurope`. The operator remained signed in to the same Azure Public subscription. The [console transcript](console.txt) records commands, UTC timestamps, output, and exit codes.

## What ran

The run used the active Visual Studio Professional subscription in WSL, with PowerShell 7.7.1, Azure CLI 2.85.0, and Codex CLI 0.179.0. The operator ran the installed PowerShell executable directly. The `hpc-azure` profile used its separate Azure CLI directory.

```bash
pwsh -NoProfile -File ./agent/examples/Initialize-LocalAzureReader.ps1 \
  -SubscriptionId "$(az account show --query id -o tsv)" \
  -ResourceGroupName rg-hpc-test
```

| Start (UTC) | Step | Result |
|---|---|---|
| 13:14:44 | Preview with `-WhatIf` | Exit 0. The selected scope matched `rg-hpc-test`. |
| 13:14:52 | First initialization | Exit 1. Azure CLI rejected `--subscription` on `az ad sp create-for-rbac`. Readback found the empty group and the local certificate. The app lookup returned no matching application. |
| 13:16:52 | Resume after the CLI fix | Exit 1. The application, certificate, and group-scoped Reader assignment were present. The first sandbox sign-in returned `No subscriptions found`. |
| 13:18:39 | Retry sign-in | Exit 0. The initializer reused the existing group and identity. The sandbox selected the intended subscription and read the group. |
| 13:19:10 | Final verification | Exit 0 for each check. Azure returned the group, the scoped Reader assignment, and the certificate expiry. The sandbox returned the expected principal and group. |

The [initializer](../../../agent/examples/Initialize-LocalAzureReader.ps1) now omits the unsupported flag. It uses the validated operator tenant for the Entra command and supplies the full Azure resource ID as the Reader scope. The sign-in succeeded on retry without a role change. That behavior is consistent with RBAC propagation delay. [Azure role assignment troubleshooting](https://learn.microsoft.com/en-us/azure/role-based-access-control/troubleshooting#symptom---role-assignment-changes-are-not-being-detected)

## State left for the next run

- `rg-hpc-test` exists in `westeurope` with provisioning state `Succeeded` and zero deployed resources.
- The service principal has a verified `Reader` assignment at `/subscriptions/<subscription-id>/resourceGroups/rg-hpc-test`. Entra reports certificate expiry at **2026-12-26 13:15:00 UTC**.
- The operator record is at `~/.local/state/hpc-azure-reader-operator/<subscription-id>-rg-hpc-test.json`. Use it for the actual Azure identifiers and local setup marker. The transcript pseudonymizes identifiers and omits credentials.

For a full deployment, use the [local Codex runbook](../../../agent/LocalCodex.md) and the [Azure acceptance checks](../../Abnahme.md). This experiment establishes the local Reader access baseline. The group was retained as the access-denial probe for the separate provisioning identity. The Reader role assignment requires separate cleanup after the experiment.

[Run 02](../20261219-02/README.md) verified the separate provisioning identity and the sandbox's access to its empty lab group.
