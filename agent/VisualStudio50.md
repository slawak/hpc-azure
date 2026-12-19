# VisualStudio50 für ein kurzlebiges HPC-Labor

**Einstieg für den Inhaber des persönlichen 50-USD-Abonnements.** Nutze diese Variante nur für eigene Entwicklungstests mit entbehrlichen Daten. Andere Ressourcen im selben Abonnement teilen sich Guthaben, regionale Quoten und das Risiko einer Abonnementsperre. Wenn ihr Ausfall oder eine Kostenüberschreitung unvertretbar wäre, verwende eine getrennte Testsubscription. Das Guthaben des persönlichen Angebots darfst du dort nicht voraussetzen.

[Bericht](docs/HPC8364-VisualStudio50.md) · [PDF](docs/HPC8364-VisualStudio50.pdf) · [Rollen und Voraussetzungen](docs/Abnahme.md) · [Betriebsgrenzen](research/vs50-guard.md) · [Kosten](research/vs50-preflight.md) · [Ablaufsteuerung](research/vs50-expiry.md)

Für die erste Fehlersuche in WSL steht der [lokale Codex-Lauf](LocalCodex.md) mit einem separaten Dienstprinzipal zur Verfügung. Beim lokalen Lauf legt der Betreiber das Zeitfenster fest. Codex führt den Test und den anschließenden Abbau der Laborressourcen selbständig aus.

**AzureRM 5.16.0.** Die [Migrationsprüfung](docs/HPC8364-AzureRM-5.16.0.md) gilt für neue Versuche mit leerem State. Ein vorheriges Labor einschließlich der Föderation und Rollenzuweisungen mit dem damaligen Controller und dem dazugehörigen Journal abbauen. Den neuen Stand separat freigeben. Die Leseprüfungen in Abschnitt 2 kontrollieren [Berechtigungsnamen](research/infra-actions.md) und [Policy-Metadaten](research/v5-policy.md). Sie ersetzen weder den Negativtest noch eine wirksame Berechtigungsprüfung.

## 1. Vor dem ersten Azure-Schreibzugriff

- Das [öffentliche Quellrepository](https://github.com/slawak/hpc-azure) enthält nur Prüfungen ohne Cloudzugriff. Den freigegebenen Code und die [OIDC-Probe](examples/agent-check.yml) für den Betrieb in ein kontrolliertes, **privates** Repository übernehmen. Nach der [OIDC-Anleitung](README.md#vertrauensstellung-für-den-agenten) das exakte Subjekt eines geschützten Environments ermitteln. Kein Vertrauen in einen beliebigen Branch, Pull Request oder das öffentliche Quellrepository. Keine Secrets aus anderen Projekten auf dem Runner.
- In Azure Public Cloud den tatsächlichen Visual-Studio-Tarif mit 50 USD, Währung, Guthaben abzüglich offener Kosten, Abrechnungsstichtag und aktive [Ausgabengrenze](https://learn.microsoft.com/azure/cost-management-billing/manage/spending-limit) prüfen. Parallel keine weiteren Versuche zulassen. Einen eigenen Alarm für das gesamte Abonnement einrichten. Die Laborwarnungen decken nur eine Gruppe ab.
- Die fünf Anbieter und Quoten in der [Vorprüfung](research/vs50-preflight.md) prüfen. Für den Standardlauf sind zehn freie regionale und zehn freie Dsv5-vCPUs in West Europe nötig. Ein Administrator mit zeitweiligen Rechten auf Richtlinien, Rollendefinitionen und deren Zuweisungen benötigt zusätzlich Schreib- und Leserechte für die neuen Gruppen, die Agentenidentität samt Föderation, die Logic App samt Laufhistorie und das Gruppenbudget. Für den Negativtest braucht er die Berechtigung, eine NSG anzulegen. Keine dieser Verwaltungsrollen an den Agenten delegieren.
- Zwei getrennte Arbeitsplätze verwenden. Der Administrator arbeitet in einer frisch geprüften Kopie, der Agent mit einem privaten Linux-Runner. PowerShell 7.4 oder neuer, Azure CLI und Terraform 1.11.4 installieren. Alle folgenden Pfade sind ab `agent/` angegeben. Keinen Admin-Login in Agentenskripten verwenden und keine Skripte oder State-Dateien des Agenten im Administratorkontext laden.
- Als ersten Versuch **nur Prepare mit 60 Minuten** ausführen. Bis zur Kontrolle in Abschnitt 5 weder `Grant` noch einen Build starten. So kannst du die unabhängige Gruppenlöschung ohne VM- oder SQL-Bereitstellung prüfen. Logic Apps kann dabei bereits geringe Kosten auslösen. Dieser Versuch prüft weder eine echte FIC-Löschung noch die Löschung einer gefüllten Laborgruppe.

## 2. Administrator plant und startet die Frist

Die Platzhalter durch unabhängig bestätigte Werte ersetzen. Der Betrag 35 USD ist ein Beispiel. `-OfferConfirmed` nur nach tatsächlicher Prüfung angeben. Der Ordner muss neu sein und außerhalb von Git liegen.

```powershell
$ErrorActionPreference = 'Stop'
$tenant = '<Tenant-GUID>'
$subscription = '<Subscription-GUID>'
$dir = Join-Path $HOME ('hpc-admin-' + [guid]::NewGuid().ToString('N'))
$proposal = @{
    VisualStudio50 = $true
    NewPrefix = 'hpcvs'
    TenantId = $tenant
    SubscriptionId = $subscription
    Location = 'westeurope'
    Directory = $dir
    Subject = 'repo:ORG@123/PRIVATES-REPO@456:environment:hpc-lab'
    OfferConfirmed = $true
    RemainingUsd = 35
    BudgetEmail = 'admin@example.com'
    LifetimeMinutes = 60
    MaxRunUsd = 12
}
$plan = & ./access/New-AgentAccess.ps1 @proposal
$plan
Get-Content -Raw (Join-Path $dir 'role.preview.json')
$access = @{ Directory = $dir; ConfirmLab = $plan.labId }
& ./access/Invoke-AgentAccess.ps1 @access -Action Prepare -AcknowledgeAutoDelete -WhatIf
```

Für den späteren vollständigen Test **neu planen**. Einen neuen Ordner, aktuelle Restmittel und `LifetimeMinutes = 360` verwenden. Die 360 Minuten umfassen Einrichtung, Prüfung, Freigabe und Test. Für den manuellen Abbau nach vier Stunden einen externen Termin setzen. Verlängerungen sind nicht vorgesehen. Bei knapper Zeit den Versuch beenden.

```powershell
az login --tenant $tenant --output none
if ($LASTEXITCODE) { throw 'Anmeldung fehlgeschlagen' }
az account set --subscription $subscription
if ($LASTEXITCODE) { throw 'Abonnement prüfen' }
az account show --query '{tenant:tenantId,subscription:id,name:name}' -o table
& ./tests/Infra.Tests.ps1 -CheckOperationsInSubscription $subscription
& ./tests/VS50Guard.Tests.ps1 -CheckAliasesInSubscription $subscription
& ./access/Invoke-AgentAccess.ps1 @access -Action Prepare -AcknowledgeAutoDelete
```

**Ab hier kann die neue Laborgruppe dauerhaft und ohne weitere Rückfrage gelöscht werden.** Die Frist beginnt vor dem ersten Schreibzugriff von `Prepare`. Der Administrator verwahrt `control.json`, die genaue Gruppen-ID und die Frist. Bei noch ausstehender RBAC-Replikation denselben `Prepare`-Aufruf mit demselben Journal wiederholen. Keine parallelen Versuche starten. Ein Abbruch in `Preparing` kann bereits Objekte hinterlassen, ohne dass der Workflow bereit ist. In diesem Fall Abbau manuell prüfen.

```powershell
& ./access/Invoke-AgentAccess.ps1 @access -Action Audit
```

Auf den ersten erfolgreichen Durchlauf der aktuellen Workflowversion warten. Der erste Lauf direkt nach der Erstellung kann vor der Rollenzuweisung liegen. Bei einer Abweichung die Ursache kontrollieren. Für den 60-Minuten-Test jetzt zu Abschnitt 5 gehen.

## 3. Vollständiger Versuch mit Agent

Das [Gruppenbudget](research/vs50-budget.md) muss 50 USD und Warnungen bei 10, 25, 40 und 45 USD zeigen. Ein neu angelegtes Budget kann vorübergehend keine Währung liefern. Solange USD unbestätigt ist, bleibt der Zugriff gesperrt. Die optionale Ausnahme `-AllowMissingBudget` wirkt nur bei einer ausdrücklichen Antwort `SubscriptionTypeNotSupported`. Vorab separat genehmigen und extern überwachen.

Nach der Kontrolle des privaten OIDC-Environments und erneutem Abgleich des Guthabens nur `agent.json` als geschützte Variable oder private Datei übergeben. Administrationsjournal, Benachrichtigungsadresse und Administratoranmeldung bleiben außerhalb des Runners. Vor der Freigabe mindestens 15 Minuten Restzeit und ausreichend Zeit für den gesamten Test sicherstellen.

```powershell
& ./access/Invoke-AgentAccess.ps1 @access -Action Grant `
    -AcknowledgeGuestControl -AcknowledgeInfrastructureControl
& ./access/Invoke-AgentAccess.ps1 @access -Action Audit
```

`Grant` prüft die aktuelle Workflowversion und die Rollenzuweisungen, verlangt die Ablehnung der verbotenen Probe-NSG und setzt die OIDC-Föderation zuletzt. Eine ungewollt angelegte Probe-NSG bewusst untersuchen. Ohne korrekte Ablehnung kein Grant. Bei unklarer Rückmeldung den Entzug aus Abschnitt 5 durchführen. Bei einem fehlgeschlagenen Audit eines bereits aktiven Zugangs ist der Entzug eine eigenständige Aktion.

## 4. Terraform, AD, Zertifikate und HPC

Der Agent folgt dem [Plan- und Apply-Ablauf](research/vs50-plan.md) in zwei getrennt freigegebenen Schritten. Die Beispiele dort enthalten alle Aufrufe für `/private/agent.json` und `/private/runtime`. Keine normalen `terraform apply`-Beispiele aus dem Grundprofil verwenden. Vor jedem Schritt wird ein ausdrückliches HTTP 403 für Kontrollgruppe, Identität und Workflow verlangt. Die beteiligten Namen stammen ausschließlich aus diesem Versuch. Ein erfolgreicher Zugriff auf den Kontrollbereich erfordert sofortigen Entzug.

Danach aus demselben verschlüsselten Laufwerk und einem neuen autorisierten Job starten. Den folgenden Ablauf erst nach Prüfung der Lizenzbedingungen ausführen. `CaTest` ist optional und wählt die eigene AD-CS-Test-CA. Ohne diesen Schritt nutzt das Labor selbstsignierte Zertifikate.

```powershell
& ./access/Connect-Agent.ps1 -Manifest /private/agent.json -Run {
    & ./access/Test-AgentBoundary.ps1 -Manifest /private/agent.json
    $id = (Get-Content -Raw /private/agent.json | ConvertFrom-Json).labId
    $lab = '/private/runtime/Invoke-Lab.ps1'
    & $lab -LabId $id -Action Domain
    & $lab -LabId $id -Action CaTest
    & $lab -LabId $id -Action Install -AcceptHpcLicense
    foreach ($step in 'Test','Rotate','Test','Rollback','Test','Rotate','Test') {
        & $lab -LabId $id -Action $step
    }
}
```

Erwartet werden beide Computes, die vorgesehene Domänenidentität und erfolgreiche Jobs vor und nach jedem Wechsel. [Abnahmebedingungen](../docs/Abnahme.md) mit Markern, Seriennummern und Sperrprüfung kontrollieren. `Retire` nur nach gesonderter Entscheidung. Bei einem abgebrochenen Apply den gespeicherten Plan weder wiederholen noch manipulieren. Der Administrator übernimmt den Abbau.

## 5. Abbau außerhalb des Runners nachweisen

**Frühes Ende oder Notfall.** Runner isolieren, Environment sperren und vom Administratorrechner widerrufen. `Revoke` belässt die unabhängige Löschung im Kontrollbereich. `DestroyLab` fordert eine weitere interaktive Bestätigung, falls die Laborgruppe noch existiert. Kein pauschales Löschen nach Präfix oder Tag.

```powershell
& ./access/Invoke-AgentAccess.ps1 @access -Action Revoke
& ./access/Invoke-AgentAccess.ps1 @access -Action DestroyLab
```

**Automatischer Ablauf.** Zum vorgesehenen Ablauf und erneut nach der asynchronen Azure-Löschung prüfen. Für den ersten Versuch den Runner und die lokale PowerShell bis dahin geschlossen lassen. Auf einem neuen Administratorrechner die geprüfte Arbeitskopie, die korrekte Azure-Anmeldung, den gesicherten Ordner und die vorab notierte Labor-ID wiederherstellen. `$access` wie in Abschnitt 2 setzen. Keine Rückmeldung oder ein laufendes DELETE genügt nicht als Nachweis.

```powershell
& ./access/Invoke-AgentAccess.ps1 @access -Action VerifyCleanup
```

Die erste erfolgreiche Prüfung kann `controlRemaining = True` zeigen. Falls der Entzug noch aussteht, jetzt `Revoke` ausführen. Bei verbleibender Laborgruppe, Föderation oder RBAC-Zuweisung sofort Ursache und Activity Log prüfen, manuell widerrufen, bei Bedarf `DestroyLab` verwenden und erneut kontrollieren. Fremde Gruppen oder nicht eindeutig markierte Ziele nicht anfassen.

```powershell
& ./access/Invoke-AgentAccess.ps1 @access -Action Revoke
& ./access/Invoke-AgentAccess.ps1 @access -Action VerifyCleanup
& ./access/Invoke-AgentAccess.ps1 @access -Action Cleanup
& ./access/Invoke-AgentAccess.ps1 @access -Action VerifyCleanup
```

Der letzte Aufruf muss `labAbsent = True`, `federationAbsent = True`, `directAgentRolesRemaining = 0` und `controlRemaining = False` melden. Erst dann das private Laufwerk mitsamt Zustand, PFX, Jobgeheimnissen und Caches vernichten. Das Verwaltungsjournal bis zum Abschluss der Nachkontrolle gesichert behalten. Verbleibende Richtlinien, Budgets, Kosten und gegebenenfalls Backup-Aufbewahrung im Portal nachprüfen. Die Kontrollgruppe mit dem wiederkehrenden Workflow erzeugt bis `Cleanup` weiterhin Ausführungen. Der [Fehlerleitfaden](research/vs50-expiry.md) beschreibt die Grenzen.
