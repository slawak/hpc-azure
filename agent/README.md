# Agentenzugriff für das HPC-Labor

Ein Administrator legt fest, welche Azure-Ressourcen der Agent verwenden darf. Der [lokale Codex-Lauf in WSL](LocalCodex.md) nutzt einen eigenen Dienstprinzipal mit kurzlebigem Zertifikat. Für GitHub-Läufe meldet sich der Agent aus einem geschützten Workflow über OpenID Connect (OIDC) mit einer eigenen verwalteten Identität an.

Für GitHub-Läufe mit dem persönlichen Visual-Studio-Guthaben beschreibt [VisualStudio50](VisualStudio50.md) die Frist, den geprüften Terraform-Plan und die automatische Gruppenlöschung. Beim lokalen Lauf führt Codex den gesamten Test einschließlich des Abbaus der Laborressourcen aus. Bei den regulären GitHub-Profilen `Operate` und `Infra` übernimmt der Betreiber den Abbau.

## Lokale Codex-Sandbox in WSL

Führe beide Skripte im Stamm des Repositorys in einer regulären PowerShell-Sitzung ab Version 7.4 aus. Installiere Codex in WSL. Für den Azure-Lesetest braucht das Beispiel die Linux-Paketinstallation der Azure CLI unter `/opt/az`.

### Sandbox erzeugen

Starte [Initialize-LocalCodexSandbox.ps1](examples/Initialize-LocalCodexSandbox.ps1).

```powershell
./agent/examples/Initialize-LocalCodexSandbox.ps1
codex sandbox -P hpc-local -- /usr/bin/printenv AZURE_CONFIG_DIR
```

Der Initialisierer übernimmt die genauen Pfade der installierten Codex-Programme und verwendet `~/.local/state/hpc-azure-agent-az` für die Azure CLI der Sandbox. Die Ausgabe des zweiten Befehls zeigt den absoluten Pfad zu diesem Verzeichnis. Das Azure-CLI-Verzeichnis des Betreibers bleibt außerhalb der Sandbox.

Bearbeite und versioniere die [Vorlage](../.codex/config.toml.template). Git ignoriert die erzeugte `.codex/config.toml` mit den lokalen Pfaden. Führe den Initialisierer nach einem Wechsel der Node- oder Codex-Installation erneut aus und starte eine neue Codex-Sitzung. Prüfe eine vorhandene handgeschriebene Konfiguration, bevor du sie einmalig mit `-ReplaceExisting` ersetzt.

`hpc-local` ist das Standardprofil für lokale Arbeit ohne Netzwerkzugriff. Wähle mit `/permissions` das Profil `hpc-azure` für den Azure-Lesetest. Der Initialisierer erzeugt mit `-EnableLocalLab` zusätzlich das Profil `hpc-lab`, den privaten Provider-Mirror-Pfad und den Starter für Terraform und PowerShell. [Lokaler Laboraufbau](LocalCodex.md#1-werkzeuge-und-sandbox-vorbereiten)

### Azure-Lesezugriff einrichten

[Initialize-LocalAzureReader.ps1](examples/Initialize-LocalAzureReader.ps1) legt eine leere Ressourcengruppe an, registriert einen eigenen Dienstprinzipal mit einem sieben Tage gültigen Zertifikat und weist ihm `Reader` an dieser Gruppe zu. Damit kann der Agent die Gruppe über Azure Resource Manager abfragen. Für den vollständigen lokalen Test verwendet [Initialize-LocalAzureLab.ps1](examples/Initialize-LocalAzureLab.ps1) eine eigene Identität und neue Ressourcengruppen. [Ablauf in WSL](LocalCodex.md)

Wähle im Betreiberterminal ein Azure-Public-Testabonnement und einen freien Gruppennamen. Das Betreiberkonto benötigt Rechte zum Erstellen der Gruppe, zum Registrieren der Entra-Anwendung und ihres Dienstprinzipals sowie zur Rollenzuweisung an der Gruppe. Prüfe mit `-WhatIf` zuerst das Ziel und die getrennte CLI-Konfiguration.

```powershell
az account set --subscription '<ID des Testabonnements>'
az account show --query '{Name:name,SubscriptionId:id,TenantId:tenantId}' -o table

$reader = @{
    SubscriptionId    = '<ID des Testabonnements>'
    ResourceGroupName = 'rg-hpc-codex-reader'
    Location          = 'westeurope'
}
./agent/examples/Initialize-LocalAzureReader.ps1 @reader -WhatIf
```

Führe die Einrichtung nach der Prüfung mit denselben Werten aus.

```powershell
./agent/examples/Initialize-LocalAzureReader.ps1 @reader
codex sandbox -P hpc-azure -- /usr/bin/az account show --query '{SubscriptionId:id,Principal:user.name,PrincipalType:user.type}' -o table
codex sandbox -P hpc-azure -- /usr/bin/az group show --subscription $reader.SubscriptionId --name $reader.ResourceGroupName --query '{Group:name,Region:location}' -o table
```

Die Kontoprüfung zeigt unter `PrincipalType` den Wert `servicePrincipal` und unter `Principal` die `ApplicationId` aus der Einrichtung. Der letzte Befehl zeigt die gewählte Ressourcengruppe. Bei einer Unterbrechung führe den Initialisierer nach Behebung des Fehlers mit denselben Werten erneut aus. Azure kann einige Minuten brauchen, bis die neue Rollenzuweisung wirksam ist.

Bewahre den ausgegebenen `OperatorRecord` mit den Kennungen für Wiederaufnahme und Abbau auf. Er liegt außerhalb des Agentenverzeichnisses. Zertifikat und Anmeldung liegen im privaten Azure-CLI-Verzeichnis der Sandbox. Entziehe nach dem Test die Reader-Zuweisung und entferne die dafür erstellte Entra-Anwendung sowie die leere Gruppe. Die Azure-Objekte bleiben auch nach Ablauf des Zertifikats bis zum Abbau bestehen.

## GitHub-Profil wählen

| Entscheidung | Operate | Infra |
|---|---|---|
| Wer baut das Labor auf? | Der Betreiber folgt dem [manuellen Aufbau](../README.md#manueller-aufbau) bis einschließlich `Install` und prüft die Jobs. | Der Administrator legt eine leere Laborgruppe an. Der Agent erstellt darin das Labor. |
| Was soll der Agent tun? | Jobs ausführen und Zertifikate wechseln | Terraform ausführen, Domäne und optional die CA einrichten, HPC installieren und testen |
| Wo gelten die Rechte? | [Einzeln an den vier VMs](access/Operate.actions.json) | [An genau einer Laborgruppe](access/Infra.actions.json) mit [Azure Policy](research/guard.md) |
| Welche Daten erhält er? | [Reduzierte Übergabe](research/operate.md) mit drei Kennwörtern, Zertifikaten und Journal | Terraform-State mit allen Kennwörtern sowie separate Zertifikate und Journal |
| Wer verwaltet SQL? | Der Betreiber bleibt SQL-Administrator. | Der Agent wird Entra-Administrator des SQL-Servers. |

**Beide Profile erlauben beliebige Befehle auf allen vier VMs.** Wer DC01 kontrolliert, kontrolliert die Labordomäne und eine dort installierte CA. Im lokalen WSL-Profil hat der Agent zusätzlich Zugriff auf die separate CA01. Über HN01 kann der Agent auf SQL zugreifen. Gib daher nur ein isoliertes, entbehrliches Labor frei. Ein Wechsel von `Infra` zu `Operate` macht gespeicherte Kennwörter oder Änderungen an den VMs nicht rückgängig.

Die [Rollen](research/infra-actions.md) erlauben dem Agenten keine eigenen Rollenzuweisungen und keinen Zugriff auf die Kontrollgruppe. Prüfe getrennt, ob er über andere Gruppen oder Identitäten zusätzliche Rechte erhält.

## Ablauf

1. Der Administrator richtet [Arbeitsplätze und GitHub](#1-arbeitsplätze-und-github-vorbereiten) ein.
2. Er [plant den Zugriff](#2-als-administrator-den-zugriff-planen) für genau ein Profil.
3. Er prüft die Ressourcen und [öffnet das Zeitfenster](#3-als-administrator-den-zugang-freigeben).
4. Der Agent [prüft seine Rechte und testet das Labor](#4-als-agent-die-rechte-prüfen-und-das-labor-testen).
5. Der Administrator [entzieht den Zugang und löscht das Labor](#5-als-administrator-den-zugang-entziehen-und-das-labor-löschen).

## 1. Arbeitsplätze und GitHub vorbereiten

Der Administrator und der Agent arbeiten in getrennten Kopien. Verwende für den Agenten einen isolierten Linux-Runner. Führe auf dem Admin-Rechner niemals Skripte oder Provider aus dem Arbeitsverzeichnis des Agenten aus. Lade dort auch keinen Terraform-State des Agenten.

Installiere PowerShell ab 7.4, Terraform 1.11.4 und die Azure CLI. Starte die lokalen Tests im Stamm des Repositorys. Alle weiteren Beispiele verwenden `agent/` als Arbeitsverzeichnis.

```powershell
Set-Location ./agent
./tests/Run.ps1
```

Lege vorab Kostenalarm, Laufzeit, erlaubten Netzwerkverkehr und den Verantwortlichen für den Abbau fest. Ein Budget warnt bei Überschreitung. Es stoppt keine Ressourcen.

### Vertrauensstellung für den Agenten

1. Lege in einem privaten GitHub-Repository das Environment `hpc-lab` an. Erlaube nur den geschützten Branch `main`. Verlange eine unabhängige Freigabe und schütze die Workflows vor ungeprüften Änderungen. Richte die Vertrauensstellung erst ein, wenn der GitHub-Tarif diese Regeln zulässt.
2. Prüfe den [Beispielworkflow](examples/agent-check.yml) und übernimm ihn in `.github/workflows/agent-check.yml`. Starte ihn manuell auf `main`. Lass die Environment-Variable `HPC_AGENT_MANIFEST` zunächst leer.
3. Übernimm aus dem ersten Schritt nur den geprüften Wert von `sub`. Dieses [OIDC-Subjekt](https://docs.github.com/en/actions/reference/security/oidc#immutable-subject-claims) identifiziert das Repository und das Environment. Je nach Repository enthält es auch die IDs von Besitzer und Repository. Kopiere niemals das Token.
4. Erlaube nur geprüfte Jobs in diesem Environment. Jeder zugelassene Job kann ein Token anfordern. Der Agent darf die Schutzregeln nicht ändern. [Details zur Anmeldung](research/login.md)

## 2. Als Administrator den Zugriff planen

Verwende ein separates Konto mit den [benötigten Rechten](docs/Abnahme.md). Registriere vorab die Anbieter `Microsoft.Compute` und `Microsoft.ManagedIdentity`. Für `Infra` brauchst du zusätzlich `Microsoft.Network` und `Microsoft.Sql`. Prüfe Mandant, Abonnement und Region.

```powershell
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
az login --tenant '<Tenant-GUID>' --output none
az account set --subscription '<Testsubscription-GUID>'
$acct = az account show -o json | ConvertFrom-Json
$acct | Select-Object id, tenantId, name, environmentName
```

Ersetze die Platzhalter durch die geprüften Werte, besonders das OIDC-Subjekt aus Schritt 1. Verwende ein neues Verzeichnis außerhalb von Git. Mit bekannten IDs läuft die Planung lokal.

```powershell
$dir = Join-Path $HOME 'hpc-admin-01'
$settings = @{
    TenantId       = $acct.tenantId
    SubscriptionId = $acct.id
    Location       = 'swedencentral'
    Subject        = 'repo:ORG@123/NAME@456:environment:hpc-lab'
    Directory      = $dir
    ReviewHours    = 8
}
```

### Operate für ein installiertes Labor

Wähle genau ein Profil. Für `Operate` setze die Labor-ID aus der Terraform-Ausgabe `lab` ein.

```powershell
$plan = ./access/New-AgentAccess.ps1 @settings -ExistingLabId 'hpcad8364-12345678'
```

### Infra für ein neues Labor

Für `Infra` gib die erlaubten VM-Größen an. Das Skript erzeugt die Labor-ID.

```powershell
$plan = ./access/New-AgentAccess.ps1 @settings -NewPrefix 'hpcad8364' `
    -VmSizes 'Standard_D4s_v5'
./tests/Infra.Tests.ps1 -CheckOperationsInSubscription $acct.id
./tests/Guard.Tests.ps1 -CheckAliasesInSubscription $acct.id
```

Prüfe vor der Freigabe die [Azure-Aktionen](research/infra-actions.md) und die [Felder der Azure Policy](research/v5-policy.md) im Zielabonnement. Die beiden Tests lesen dafür den Operationskatalog und die Policy-Aliase. Kläre fehlende Rechte anhand der konkreten Fehlermeldung. Ergänze keine pauschalen Berechtigungen.

## 3. Als Administrator den Zugang freigeben

### Ressourcen vorbereiten

Prüfe zuerst die geplante Rolle und die Vorschau mit `-WhatIf`. Führe `Prepare` erst nach dieser Prüfung aus.

```powershell
$plan
Get-Content -Raw (Join-Path $dir 'role.preview.json')
$access = @{Directory=$dir; ConfirmLab=$plan.labId}
./access/Invoke-AgentAccess.ps1 @access -Action Prepare -WhatIf
```

Wenn Profil, Abonnement und Labor-ID stimmen, lege die Ressourcen an und prüfe sie.

```powershell
./access/Invoke-AgentAccess.ps1 @access -Action Prepare
./access/Invoke-AgentAccess.ps1 @access -Action Audit
```

Erwarte nach `Prepare` und `Audit` den Status `Prepared`. `Prepare` legt eine Kontrollgruppe und eine verwaltete Identität an. Die Identität hat noch keinen Zugriff. Für `Infra` erstellt das Skript zusätzlich die Laborgruppe und weist ihr eine Richtlinie zu. Für `Operate` prüft es die vier vorhandenen VM-IDs und die Identität von HN01.

### Dateien übergeben

- Bewahre `control.json`, `access.lock` und die Rollendefinition geschützt auf dem Admin-Rechner auf. Für den Entzug brauchst du `control.json`.
- Trage den Inhalt von `agent.json` in die geschützte GitHub-Environment-Variable `HPC_AGENT_MANIFEST` ein. Die Datei enthält Kennungen und keine Zugangsdaten.
- **Nur Operate.** Erzeuge zusätzlich die [private Übergabe](research/operate.md) aus deiner vertrauenswürdigen Kopie mit State, Journal und PFX. Passe die absoluten Pfade an.

```powershell
./access/Export-OperatorHandoff.ps1 -Manifest (Join-Path $dir 'agent.json') `
    -Repository '/privat/admin/hpc-azure-ad' -Handoff '/privat/admin/transfer'
```

Übertrage die drei Kennwörter, PFX-Dateien und das Journal verschlüsselt auf den exklusiven Runner. Halte sie aus Git, Manifest, CI-Artefakten und Logs heraus. Ab der Übergabe darf nur noch der Agent das Labor steuern.

### Zeitfenster öffnen

Dieser Aufruf erteilt Zugriff für einen geplanten Zeitraum von zwei Stunden. Lass die Sitzung auf dem Admin-Rechner offen. Starte den genehmigten GitHub-Job während dieses Zeitfensters separat.

```powershell
$approval = @{AcknowledgeGuestControl=$true}
if ($plan.profile -eq 'Infra') { $approval.AcknowledgeInfrastructureControl=$true }
./access/Open-AgentWindow.ps1 @access @approval -Minutes 120
```

**Der Timer läuft lokal.** Bei einem Ausfall des Rechners, der Anmeldung oder des Netzes kann der Entzug ausbleiben. Halte eine zweite Admin-Sitzung für den [manuellen Entzug](#zugriff-entziehen) bereit. `ReviewHours` setzt nur einen Kontrolltermin.

Bei `Infra` versucht das Skript vor der Freigabe, die Netzwerksicherheitsgruppe `deny-probe-<labId>` anzulegen. Die [zugewiesene Richtlinie](research/guard.md) muss das ausdrücklich verbieten. Entsteht die Gruppe trotzdem, bleibt der Zugang gesperrt. Prüfe die Ursache und entferne nur die eindeutig zugeordnete Testgruppe. Wiederhole die Prüfung, sobald die Richtlinie greift.

## 4. Als Agent die Rechte prüfen und das Labor testen

Starte den Beispielworkflow mit gesetztem `HPC_AGENT_MANIFEST` erneut. Die erlaubten Lesezugriffe müssen gelingen. Für die Kontrollgruppe muss Azure HTTP 403 liefern. Bei `Operate` muss der Status jeder VM abrufbar sein. Stoppe bei jeder Abweichung.

Der Beispielworkflow prüft nur die Anmeldung und die Zugriffsgrenzen. Ergänze für den Betrieb einen separat geprüften Schritt mit geschütztem Arbeitsverzeichnis. Setze `$manifestPath` auf die lokale Kopie von `agent.json`. Verwende in jedem Job dasselbe private Laufwerk, wechsle in `agent/` und setze die Pfadvariablen erneut.

### Operate im bestehenden Labor

Verwende eine frische Kopie ohne State oder installierte Provider. Die private Übergabe und die Arbeitskopie liegen auf demselben lokalen Datenträger. Beim ersten Aufruf verschiebt das Skript das Journal. Halte die Übergabe und die Arbeitskopie danach zusammen.

```powershell
& ./access/Connect-Agent.ps1 -Manifest $manifestPath -Run {
    & ./access/Test-AgentBoundary.ps1 -Manifest $manifestPath
    & ./access/Invoke-OperatorLab.ps1 -Manifest $manifestPath `
        -Repository '/privat/runner/hpc-azure-ad' -Handoff '/privat/runner/transfer' -Action Test
}
```

Rufe für den Wechsel anschließend `Rotate` und `Test` auf. Für einen Rückwechsel folgen `Rollback`, `Rotate` und `Test`. Gib `Retire` erst nach der [Abnahme](../docs/Abnahme.md) frei.

### Infra in der neuen Laborgruppe

Erstelle einmalig eine getrennte Arbeitskopie aus den [freigegebenen Dateien](access/Lab.files.json). Wähle dafür ein neues Verzeichnis in einem geschützten Ordner außerhalb von Git. Terraform verwendet die vorhandene Laborgruppe. Mit `-VmSize` kannst du eine [zugelassene Größe](research/terraform.md) auswählen.

```powershell
$runtime = '/privat/runner/hpc-build'
./access/Initialize-AgentWorkspace.ps1 -Manifest $manifestPath -Destination $runtime
& ./access/Connect-Agent.ps1 -Manifest $manifestPath -Run {
    & ./access/Test-AgentBoundary.ps1 -Manifest $manifestPath
    terraform "-chdir=$runtime/infra" init -input=false -lockfile=readonly
    if ($LASTEXITCODE) { throw 'init fehlgeschlagen' }
    terraform "-chdir=$runtime/infra" validate
    if ($LASTEXITCODE) { throw 'validate fehlgeschlagen' }
    terraform "-chdir=$runtime/infra" plan -input=false '-out=lab.tfplan'
    if ($LASTEXITCODE) { throw 'plan fehlgeschlagen' }
}
```

Wende nur den unabhängig geprüften Plan im selben privaten Arbeitsbereich an. Prüfe vorher die [Microsoft-Lizenzbedingungen](https://www.microsoft.com/en-us/download/details.aspx?id=108895). Verwende `-AcceptHpcLicense` nur bei Zustimmung. Lass die Zeile mit `CaTest` für selbstsignierte Zertifikate weg.

```powershell
& ./access/Connect-Agent.ps1 -Manifest $manifestPath -Run {
    & ./access/Test-AgentBoundary.ps1 -Manifest $manifestPath
    terraform "-chdir=$runtime/infra" apply -input=false lab.tfplan
    if ($LASTEXITCODE) { throw 'apply fehlgeschlagen' }
    Remove-Item -LiteralPath "$runtime/infra/lab.tfplan"
    $id = (Get-Content -Raw $manifestPath | ConvertFrom-Json).labId
    & "$runtime/Invoke-Lab.ps1" -LabId $id -Action Domain
    # Optionale eigene CA im neuen Forest
    & "$runtime/Invoke-Lab.ps1" -LabId $id -Action CaTest
    & "$runtime/Invoke-Lab.ps1" -LabId $id -Action Install -AcceptHpcLicense
    & "$runtime/Invoke-Lab.ps1" -LabId $id -Action Test
}
```

Prüfe die Jobs nach dem Wechsel auf v2 und nach dem Rückwechsel auf v1. Wechsle anschließend wieder auf v2. Gib `Retire` erst nach der [Abnahme](../docs/Abnahme.md) in einem eigenen Aufruf frei.

```powershell
& ./access/Connect-Agent.ps1 -Manifest $manifestPath -Run {
    & ./access/Test-AgentBoundary.ps1 -Manifest $manifestPath
    $id = (Get-Content -Raw $manifestPath | ConvertFrom-Json).labId
    foreach ($step in 'Rotate','Test','Rollback','Test','Rotate','Test') {
        & "$runtime/Invoke-Lab.ps1" -LabId $id -Action $step
    }
}
```

Führe weitere Aktionen einzeln im selben Arbeitsverzeichnis aus. `All` entfernt am Ende auch das Zertifikat v1.

## 5. Als Administrator den Zugang entziehen und das Labor löschen

### Zugriff entziehen

Stoppe bei einem Notfall die aktiven Jobs, isoliere den Runner und sperre das Environment. Mit den folgenden Befehlen kannst du den Zugang auch nach einem Ausfall des lokalen Timers entziehen und prüfen.

```powershell
$dir = Join-Path $HOME 'hpc-admin-01'
$control = Get-Content -Raw (Join-Path $dir 'control.json') | ConvertFrom-Json
$access = @{Directory=$dir; ConfirmLab=$control.labId}
./access/Invoke-AgentAccess.ps1 @access -Action Revoke
./access/Invoke-AgentAccess.ps1 @access -Action Audit
```

`Revoke` entfernt die OIDC-Vertrauensstellung, die bekannten Rollenzuweisungen und die Agentenidentität. Warte bei `Revoking` auf die Aktualisierung in Azure, prüfe die Meldung und wiederhole `Revoke`. Kontrolliere den Status `Revoked`, bevor du fortfährst.

Bereits ausgegebene Tokens, laufende Prozesse, SQL-Rechte und Kopien der Schlüssel können weiter bestehen. Vergib im selben Labor keine neue Identität an den Agenten.

### Labor löschen

**Nur Infra.** Prüfe nach dem Entzug in Azure, welche Ressourcen zur Laborgruppe gehören. Die folgende Aktion löscht die ganze Gruppe einschließlich Domäne, CA, Datenbanken und Datenträger. Sie verlangt eine zusätzliche Bestätigung.

```powershell
./access/Invoke-AgentAccess.ps1 @access -Action DestroyLab
```

Warte auf die abgeschlossene Löschung und kontrolliere das Ergebnis.

**Nur Operate.** Der Eigentümer löscht das Labor mit dem [eigenen Terraform-State](../README.md#6-azure-ressourcen-löschen). Der Agent hat dafür keine Azure-Rechte.

### Kontrollgruppe bereinigen

Entferne nach dem Entzug und dem Abbau die verbleibenden Rollen und die leere Kontrollgruppe.

```powershell
./access/Invoke-AgentAccess.ps1 @access -Action Cleanup
./access/Invoke-AgentAccess.ps1 @access -Action Audit
```

Prüfe den Status `Cleaned` und kontrolliere in Azure, dass die Kontrollgruppe tatsächlich gelöscht ist. Bewahre Kontrollprotokoll, Azure-Aktivitätsprotokoll, Entra-Anmeldungen und Abrechnung getrennt auf. Dokumentiere den Abschluss im [Abnahmeprotokoll](docs/Abnahme.md).
