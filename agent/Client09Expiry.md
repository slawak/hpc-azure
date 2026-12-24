# Lauf 09 automatisch abbauen

Die optionale [Abschaltung für den lokalen Lauf 09](examples/Set-Client09Expiry.ps1) startet in Azure unabhängig von Agent, Rechner und Terraform. **Bei Ablauf des Agentenzertifikats darf sie die gesamte Laborgruppe löschen**, einschließlich SQL, Domäne, CA und CL01. Verwende dafür ausschließlich eine eigene, entbehrliche Gruppe. Lege dort keine fremden Ressourcen ab.

## Vor dem Agentenstart

Arbeite im vertrauenswürdigen WSL-Terminal mit dem interaktiven Azure-Konto des Betreibers. Benötigt werden PowerShell ab 7.4, der registrierte Anbieter `Microsoft.Logic` und Rechte zum Verwalten der Kontrollgruppe, der Logic App, der benutzerdefinierten Rolle und ihrer Zuweisung. Der Agent erhält keine zusätzlichen Rechte.

1. Führe die [lokale Vorbereitung](LocalCodex.md) mit `Prepare -Client09` und anschließend `Audit` aus. Halte den Agenten angehalten. Der Zugang liegt ab `Active` bereits im Übergabeverzeichnis.
2. Prüfe mit `-WhatIf` die Ressourcen-IDs und den UTC-Termin. `@azure` enthält wie bei `Prepare` die Parameter `SubscriptionId` und `TenantId`. Verwende die von `Prepare` gemeldete Labor-ID.
3. Richte den Timer einmal ein. Prüfe ihn nach einem erfolgreichen Intervall. Ein erneutes `Setup` verschiebt den Termin nicht.

```powershell
$target = @{ ConfirmLab = $lab.LabId }
$timer = './agent/examples/Set-Client09Expiry.ps1'
& $timer @azure @target -Action Setup -AcknowledgeAutoDelete -WhatIf
& $timer @azure @target -Action Setup -AcknowledgeAutoDelete
```

```powershell
& $timer @azure @target -Action Audit
```

Starte den Agenten bei Verwendung des Timers erst nach `HealthyRunVerified = True`. `Audit` verlangt einen erfolgreichen Lauf der aktuellen Workflowversion innerhalb der letzten zehn Minuten. Die erste Ausführung kann vor der Rechtevergabe stattfinden. Warte gegebenenfalls das nächste Drei-Minuten-Intervall ab. Ein erfolgreicher Lesetest vor Ablauf weist die spätere Löschung noch nicht nach.

## Was Azure tun darf

- In `rg-hpcctl-<erste acht Zeichen der Lease-ID>` läuft eine [Logic App mit eigener systemseitiger Identität](https://learn.microsoft.com/azure/logic-apps/authenticate-with-managed-identity). Sie braucht weder das Zertifikat des Agenten noch ein Kennwort. Die drei Gruppen für Labor, Kontrolle und Negativprobe müssen verschieden sein.
- Die einzige angelegte Rollenzuweisung für den Timer gilt genau an der Laborgruppe. Die [benutzerdefinierte Rolle](https://learn.microsoft.com/azure/role-based-access-control/custom-roles) erlaubt nur `Microsoft.Resources/subscriptions/resourceGroups/read` und `Microsoft.Resources/subscriptions/resourceGroups/delete`. Das Skript kontrolliert direkte Zuweisungen im gewählten Abonnement. Prüfe zusätzliche geerbte oder gruppenbasierte Rechte separat.
- Die [Wiederholung](https://learn.microsoft.com/azure/logic-apps/concepts-schedule-automated-recurring-tasks-workflows) liest alle drei Minuten die fest eingetragene Gruppen-ID. Erst nach Ablauf der ursprünglichen Frist und bei passender ID sowie passenden Tags `hpcLab` und `hpcLease` sendet die Logic App eine Löschanforderung an genau diese ID. Sie sucht keine Gruppen anhand von Tags. Änderungen an den Tags der Laborgruppe sind hierfür nicht erforderlich.
- Kontrollgruppe und Workflow tragen zusätzlich `hpcOwner=Client09Expiry` und `hpcExpiry`. Das private Betreiberverzeichnis enthält `control.json` und `expiry09.json`. Ein Wechsel der Identität, der Gruppe oder der Laufzeit führt zum Abbruch der Prüfung. Die Tags schützen vor Verwechslungen. Administratoren mit Schreibrechten können die Konfiguration verändern.
- Das Skript verwendet die [HTTP-Aktionen und Kontrollen des VS50-Timers](access/VS50.Watchdog.ps1). Der lokale Zugang verwendet ein Zertifikat. Die Logic App erhält keine Rechte in Entra und löscht weder die App-Registrierung noch den Dienstprinzipal.

## Abschließen und Fehler behandeln

Nutze im Normalfall vor der Frist weiterhin `Destroy` und `Check` im Agenten. Stoppe den Agenten anschließend. Auch nach einer automatischen Löschung bleiben die folgenden Aufgaben beim Betreiber.

```powershell
./agent/examples/Initialize-LocalAzureLab.ps1 @azure @target -Action Revoke
./agent/examples/Initialize-LocalAzureLab.ps1 @azure @target -Action Cleanup
& $timer @azure @target -Action Remove -WhatIf
& $timer @azure @target -Action Remove
```

`Remove` erwartet `Cleaned` und eine fehlende Laborgruppe. Das Skript entfernt den eigenen Timer, dessen Rolle und die leere, markierte Kontrollgruppe. Bei abweichenden Tags oder zusätzlichen Ressourcen bricht es ab. Prüfe danach, dass beide Gruppen fehlen. Archiviere beide Betreiberdateien zusammen, bevor du den nächsten Lauf vorbereitest.

**Der Timer garantiert keine Kostenobergrenze.** Azure kann die [Gruppenlöschung](https://learn.microsoft.com/azure/azure-resource-manager/management/delete-resource-group) verzögert bearbeiten oder etwa wegen einer Sperre ablehnen. Prüfe bei fehlender Löschung den tatsächlichen Gruppenstatus, das Azure-Aktivitätsprotokoll, die Workflowläufe, Tags und Sperren. Stoppe den Agenten, widerrufe seinen Zugang und kläre die Ursache vor `Cleanup`. Nach erfolgreicher Löschung können weitere Aufrufe bis `Remove` mit 403 oder 404 fehlschlagen und [Kosten verursachen](https://azure.microsoft.com/pricing/details/logic-apps/).

Der [Offline-Test](tests/Client09Expiry.Tests.ps1) simuliert die ARM-Antworten, Eigentumsprüfungen, Rollen, Frist, Wiederholungen und den Abbau. Für die Abnahme in Azure protokolliere zusätzlich den letzten erfolgreichen Lesetest, die Löschanforderung nach Ablauf, die fehlende Laborgruppe, die unveränderte Prüfgruppe und die abschließende Entfernung des Timers.
